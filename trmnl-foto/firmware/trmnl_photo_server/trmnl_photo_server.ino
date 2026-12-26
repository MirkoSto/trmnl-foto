// TRMNL 7.5" DIY Kit - prijem slika preko lokalne mreže
//
// Pritisak na D1 (ili reset): ploča se probudi, poveže na Wi-Fi i 60 s
// prima slike na http://trmnl.local. Svaki zahtev produžava budnost za 60 s.
// Nova slika se čuva u flash memoriji (FFat) i odmah iscrtava.
// Posle toga deep sleep - slika ostaje na ekranu bez struje.
//
// API:
//   GET  /api/info    -> JSON: rezolucija, format, baterija, da li ima sliku
//   POST /api/image   -> multipart upload, polje "file", tačno 192000 bajtova
//                        (4 bita po pikselu, 2 piksela u bajtu, levi u bitovima 7..4,
//                         0=crno 1=tamnosivo 2=svetlosivo 3=belo)
//   POST /api/sleep   -> odmah na spavanje (štedi bateriju posle slanja)
//
// Arduino podešavanja (Tools):
//   Board: XIAO_ESP32S3_PLUS
//   PSRAM: OPI PSRAM
//   Partition Scheme: 16M Flash (2MB APP/12.5MB FATFS)   <- podrazumevana
//   USB CDC On Boot: Enabled
//
// U secrets.h upiši ime i lozinku Wi-Fi mreže (samo 2,4 GHz).

#include "driver.h"
#include <TFT_eSPI.h>
#include <WiFi.h>
#include <WebServer.h>
#include <ESPmDNS.h>
#include <FFat.h>
#include "esp_sleep.h"
#include "driver/rtc_io.h"
#include "secrets.h"

#define HOSTNAME   "trmnl"
#define IMG_W      800
#define IMG_H      480
#define IMG_BYTES  (IMG_W * IMG_H / 2)
#define IMG_PATH   "/image.bin"
#define TMP_PATH   "/upload.tmp"
#define AWAKE_MS   60000UL

// Baterija (prema Seeed wiki-ju)
#define BATTERY_PIN 1      // GPIO1 (A0)
#define ADC_EN_PIN  6      // GPIO6 (A5)
#define CALIBRATION_FACTOR 0.968

const gpio_num_t BTN_D1 = GPIO_NUM_2;   // D1 na XIAO ESP32-S3

EPaper epaper = EPaper();
WebServer server(80);

uint32_t lastActivity = 0;
bool grayModeReady = false;
bool pendingDraw = false;
bool sleepRequested = false;

File uploadFile;
size_t uploadSize = 0;
bool uploadOk = false;

// ---------------------------------------------------------------- pomoćne

float readBattery() {
  pinMode(ADC_EN_PIN, OUTPUT);
  digitalWrite(ADC_EN_PIN, HIGH);
  delay(10);
  analogReadResolution(12);
  analogSetPinAttenuation(BATTERY_PIN, ADC_11db);
  long sum = 0;
  for (int i = 0; i < 16; i++) { sum += analogRead(BATTERY_PIN); delay(2); }
  digitalWrite(ADC_EN_PIN, LOW);
  return (sum / 16.0 / 4095.0) * 3.6 * 2.0 * CALIBRATION_FACTOR;
}

void showMessage(const char *line1, const char *line2) {
  // crno-beli prikaz poruke (koristi se samo kad još nema slike)
  epaper.fillScreen(TFT_WHITE);
  epaper.setTextColor(TFT_BLACK, TFT_WHITE);
  epaper.setTextSize(4);
  epaper.drawString(line1, 40, 60);
  epaper.setTextSize(2);
  epaper.drawString(line2, 40, 140);
  epaper.update();
}

bool drawImageFromFile() {
  File f = FFat.open(IMG_PATH, "r");
  if (!f) return false;
  if (f.size() != IMG_BYTES) { f.close(); return false; }

  uint8_t *buf = (uint8_t *)ps_malloc(IMG_BYTES);
  if (!buf) { f.close(); Serial.println("Nema PSRAM-a (Tools -> PSRAM -> OPI PSRAM)"); return false; }
  size_t n = f.read(buf, IMG_BYTES);
  f.close();
  if (n != IMG_BYTES) { free(buf); return false; }

  if (!grayModeReady) {
    epaper.fillScreen(TFT_WHITE);
    epaper.update();                    // čist ekran pre prelaska u sivi režim
    epaper.initGrayMode(GRAY_LEVEL4);
    grayModeReady = true;
  }
  epaper.fillScreen(TFT_GRAY_3);
  epaper.pushImage(0, 0, IMG_W, IMG_H, (uint16_t *)buf);
  epaper.update();
  free(buf);
  return true;
}

void goToSleep() {
  Serial.println("Spavam.");
  Serial.flush();
  server.stop();
  MDNS.end();
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);
  rtc_gpio_pullup_en(BTN_D1);
  rtc_gpio_pulldown_dis(BTN_D1);
  esp_sleep_enable_ext0_wakeup(BTN_D1, 0);
  esp_deep_sleep_start();
}

// ---------------------------------------------------------------- HTTP

void handleInfo() {
  lastActivity = millis();
  uint32_t left = AWAKE_MS;   // svaki zahtev resetuje odbrojavanje
  char json[256];
  snprintf(json, sizeof(json),
           "{\"name\":\"%s\",\"width\":%d,\"height\":%d,\"bits\":2,"
           "\"format\":\"4bpp-packed-0black-3white\",\"bytes\":%d,"
           "\"battery\":%.2f,\"has_image\":%s,\"awake_left_ms\":%lu}",
           HOSTNAME, IMG_W, IMG_H, IMG_BYTES, readBattery(),
           FFat.exists(IMG_PATH) ? "true" : "false", (unsigned long)left);
  server.send(200, "application/json", json);
}

void handleImageUpload() {
  lastActivity = millis();
  HTTPUpload &up = server.upload();
  if (up.status == UPLOAD_FILE_START) {
    uploadSize = 0;
    uploadOk = false;
    uploadFile = FFat.open(TMP_PATH, "w");
  } else if (up.status == UPLOAD_FILE_WRITE) {
    if (uploadFile) {
      uploadFile.write(up.buf, up.currentSize);
      uploadSize += up.currentSize;
    }
  } else if (up.status == UPLOAD_FILE_END) {
    if (uploadFile) uploadFile.close();
    uploadOk = (uploadSize == IMG_BYTES);
  } else if (up.status == UPLOAD_FILE_ABORTED) {
    if (uploadFile) uploadFile.close();
    FFat.remove(TMP_PATH);
    uploadOk = false;
  }
}

void handleImageDone() {
  lastActivity = millis();
  if (!uploadOk) {
    FFat.remove(TMP_PATH);
    char msg[128];
    snprintf(msg, sizeof(msg), "{\"ok\":false,\"error\":\"ocekujem %d bajtova, stiglo %u\"}",
             IMG_BYTES, (unsigned)uploadSize);
    server.send(400, "application/json", msg);
    return;
  }
  FFat.remove(IMG_PATH);
  FFat.rename(TMP_PATH, IMG_PATH);
  server.send(200, "application/json", "{\"ok\":true}");
  pendingDraw = true;            // crtamo posle odgovora, da aplikacija ne čeka
}

void handleSleep() {
  server.send(200, "application/json", "{\"ok\":true}");
  sleepRequested = true;
}

// ---------------------------------------------------------------- setup/loop

void setup() {
  Serial.begin(115200);
  delay(200);
  lastActivity = millis();

  epaper.begin();

  if (!FFat.begin(true)) {       // true = formatiraj ako je prazno (prvi put traje duže)
    Serial.println("FFat greska - proveri Partition Scheme");
  }

  WiFi.mode(WIFI_STA);
  WiFi.setHostname(HOSTNAME);
  WiFi.begin(WIFI_SSID, WIFI_PASS);
  Serial.print("Povezujem na Wi-Fi");
  uint32_t t0 = millis();
  while (WiFi.status() != WL_CONNECTED && millis() - t0 < 15000) {
    delay(250);
    Serial.print(".");
  }
  Serial.println();

  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("Wi-Fi nije uspeo.");
    if (!FFat.exists(IMG_PATH)) showMessage("Nema Wi-Fi veze", "Proveri secrets.h (ime i lozinka mreze, 2,4 GHz).");
    delay(AWAKE_MS);             // ostavi vreme za USB upload
    goToSleep();
  }

  Serial.printf("IP: %s  (http://%s.local)\n", WiFi.localIP().toString().c_str(), HOSTNAME);
  MDNS.begin(HOSTNAME);
  MDNS.addService("http", "tcp", 80);
  MDNS.addServiceTxt("http", "tcp", "device", "trmnl-diy");

  server.on("/api/info", HTTP_GET, handleInfo);
  server.on("/api/image", HTTP_POST, handleImageDone, handleImageUpload);
  server.on("/api/sleep", HTTP_POST, handleSleep);
  server.begin();

  if (!FFat.exists(IMG_PATH)) {
    char line[96];
    snprintf(line, sizeof(line), "Posalji sliku na http://%s.local  (%s)",
             HOSTNAME, WiFi.localIP().toString().c_str());
    showMessage("Spreman za sliku", line);
  }
  // Ako slika već postoji, ne crtamo ponovo - e-ink je i dalje prikazuje.

  lastActivity = millis();
}

void loop() {
  server.handleClient();

  if (pendingDraw) {
    pendingDraw = false;
    Serial.println("Crtam novu sliku...");
    if (!drawImageFromFile()) Serial.println("Crtanje nije uspelo.");
    lastActivity = millis();
  }

  if (sleepRequested || millis() - lastActivity > AWAKE_MS) {
    delay(100);                  // da odgovor na /api/sleep stigne do klijenta
    goToSleep();
  }
  delay(2);
}
