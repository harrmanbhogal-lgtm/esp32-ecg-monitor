// ESP32 ECG monitor - AD8232 -> ADC1_CH6 (GPIO34), SSD1306 OLED, BLE, 250 Hz.
#include <Arduino.h>
#include <Wire.h>
#include <Adafruit_GFX.h>
#include <Adafruit_SSD1306.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>

extern "C" {
    #include "ecg_core.h"
    #include "ecg_coeffs.h"
    #include "demo_ecg.h"
}

// --- ESP32 HARDWARE PINS ---
#define PIN_ECG_ADC    34
#define PIN_LO_PLUS    32
#define PIN_LO_MINUS   33
#define PIN_DEMO_BTN   0
#define PIN_AD8232_SDN 25
#define PIN_ALERT_LED  2

// --- BUZZER CONFIGURATION ---
#define PIN_BUZZER        27
#define BUZZER_ACTIVE_LOW 1
#define USE_PASSIVE_PWM   0

// --- SCALING / TUNING ---
#define ADC_COUNTS_PER_MV  1365.0f
#define DEMO_COUNTS_PER_MV 200.0f
#define LIVE_THR_FRAC      0.22f
#define SIM_PREROLL        2600

// --- OLED ---
#define SCREEN_WIDTH  128
#define SCREEN_HEIGHT 64
Adafruit_SSD1306 display(SCREEN_WIDTH, SCREEN_HEIGHT, &Wire, -1);
#define SAMPLE_PERIOD_US (1000000 / ECG_FS)

// --- BLE ---
#define SERVICE_UUID        "4fafc201-1fb5-459e-8fcc-c5c9c331914b"
#define CHARACTERISTIC_UUID "beb5483e-36e1-4688-b7f5-ea07361b26a8"
static BLECharacteristic *pCharacteristic = nullptr;
static bool deviceConnected = false;

class MyServerCallbacks : public BLEServerCallbacks {
    void onConnect(BLEServer*)      { deviceConnected = true; }
    void onDisconnect(BLEServer* s) { deviceConnected = false; s->startAdvertising(); }
};

// --- STATE ---
static EcgCore  core;
static bool     demo_mode = false;
static uint32_t demo_idx  = 0;
static float    dc_slow   = 2048.0f;

static volatile float g_bpm       = 0.0f;
static volatile int   g_verdict   = 0;
static volatile bool  g_leads_off = false;
static volatile bool  g_sim       = false;

static const char* state_labels[] = {
    "STARTING...", "NORMAL", "ECTOPIC BEAT!", "SLOW RATE", "FAST RATE", "RAPID RHYTHM!"
};

// --- ALERTS & BUZZER LOGIC ---
#define ALARM_REPEAT_MS 3000
#define BUZZ_TICKS_LIVE 0
#define BUZZ_ON_SLOW    0
static volatile uint32_t g_beat_count = 0;

static uint8_t  buz_n = 0;
static uint16_t buz_on_ms = 0, buz_off_ms = 0;
static bool     buz_state = false;
static uint32_t buz_t = 0;

#if PIN_BUZZER >= 0
static inline void buz_pin(bool on) {
#if USE_PASSIVE_PWM
    if (on) {
        ledcWriteTone(0, 2730);
    } else {
        ledcWrite(0, 0);
        digitalWrite(PIN_BUZZER, (BUZZER_ACTIVE_LOW != 0) ? HIGH : LOW);
    }
#else
    digitalWrite(PIN_BUZZER, (on != (BUZZER_ACTIVE_LOW != 0)) ? HIGH : LOW);
#endif
}

static void buz_play(uint8_t n, uint16_t on_ms, uint16_t off_ms) {
    buz_pin(false);
    buz_n = n; buz_on_ms = on_ms; buz_off_ms = off_ms; buz_state = false; buz_t = 0;
}

static void buz_service(uint32_t now) {
    if (buz_state) {
        if (now >= buz_t) { buz_pin(false); buz_state = false; buz_t = now + buz_off_ms; if (buz_n) buz_n--; }
    } else if (buz_n > 0 && now >= buz_t) {
        buz_pin(true); buz_state = true; buz_t = now + buz_on_ms;
    }
}
#endif

static void service_alerts() {
    int  st    = g_verdict;
    bool alert = !g_leads_off && st >= 2 && st <= 5;
    digitalWrite(PIN_ALERT_LED, alert ? HIGH : LOW);
#if PIN_BUZZER >= 0
    static int      prev_state = 0;
    static uint32_t seen = 0, next_alarm_ms = 0;
    uint32_t now = millis();
    uint32_t bc  = g_beat_count;
    
    if (alert && (BUZZ_ON_SLOW || st != 3)) {
        if (st != prev_state) next_alarm_ms = 0;
        if (now >= next_alarm_ms) {
            if (st == 5)      { buz_play(3, 130, 70);  next_alarm_ms = now + 2000; }
            else if (st == 2) { buz_play(1, 450, 0);   next_alarm_ms = now + ALARM_REPEAT_MS; }
            else              { buz_play(2, 220, 120); next_alarm_ms = now + ALARM_REPEAT_MS; }
        }
    } else if (!g_leads_off && st == 1 && (bc - seen) == 1 && (g_sim || BUZZ_TICKS_LIVE)) {
        buz_play(1, 65, 0);
    }
    seen = bc;
    prev_state = alert ? st : 0;
    buz_service(now);
#endif
}

// --- DSP RESET ---
static void reset_state() {
    Ecg_Init(&core, ecg_coeffs, ECG_NUM_STAGES);
    Ecg_SetThresholdFraction(&core, demo_mode ? 0.10f : LIVE_THR_FRAC);
    g_bpm = 0.0f;
    g_verdict = 0;
}

// --- PROCESS ONE SAMPLE ---
static void process_sample(float mv, bool serial_out) {
    uint32_t nb0 = core.nbeats; // FIXED: Direct struct access
    Ecg_Push(&core, mv);

    EcgEvent ev;
    int beat = 0, lag = 0, rr = 0;
    
    while (Ecg_PopEvent(&core, &ev)) {
        g_verdict = ev.state;
        beat = 1;
        lag  = (int)(ev.emitted_at - ev.rpk);
        rr   = (ev.bpm > 0.0f) ? (int)(60000.0f / ev.bpm + 0.5f) : 0;
    }
    if (!beat && core.nbeats != nb0) beat = 1;
    
    if (serial_out && beat) {
        g_beat_count += (core.nbeats - nb0);
    }

    float bpm = Ecg_LiveBpm(&core);
    if (core.nbeats > 0 && Ecg_SamplesSinceBeat(&core) > 4 * ECG_FS) { // FIXED: Direct struct access
        bpm = 0.0f;
        g_verdict = 0;
    }
    g_bpm = bpm;
    
    if (serial_out) {
        char buf[64];
        snprintf(buf, sizeof(buf), "%.3f,%.1f,%d,%d,%d,%d",
                 Ecg_LastFiltered(&core), bpm, (int)g_verdict, beat, lag, rr);
        Serial.println(buf);

        // BLE notify same packet
        if (deviceConnected && pCharacteristic) {
            pCharacteristic->setValue(buf);
            pCharacteristic->notify();
        }
    }
}

// --- MODE SWITCH ---
static void start_mode(bool sim);
static void run_selftest() {
    Ecg_Init(&core, ecg_coeffs, ECG_NUM_STAGES);
    Ecg_SetThresholdFraction(&core, 0.10f);
    Serial.print("SELFTEST START\n");
    EcgEvent ev;
    for (uint32_t i = 0; i < DEMO_LEN; i++) {
        Ecg_Push(&core, (float)demo_ecg[i] / DEMO_COUNTS_PER_MV);
        while (Ecg_PopEvent(&core, &ev)) Serial.printf("EV,%u,%d\n", (unsigned)ev.rpk, (int)ev.state);
    }
    Serial.print("SELFTEST DONE\n");
    start_mode(demo_mode);
}

static void start_mode(bool sim) {
    demo_mode = sim;
    g_sim = sim;
    reset_state();
    demo_idx = 0;
    if (demo_mode) {
        uint32_t pre = (DEMO_LEN > SIM_PREROLL + 500) ? SIM_PREROLL : 0;
        for (uint32_t i = 0; i < pre; i++)
            process_sample((float)demo_ecg[i] / DEMO_COUNTS_PER_MV, false);
        demo_idx = pre;
    } else {
        dc_slow = (float)analogRead(PIN_ECG_ADC);
    }
}

// --- OLED TASK (Core 0) ---
static void oled_task(void*) {
    for (;;) {
        display.clearDisplay();
        display.setTextSize(1);
        display.setTextColor(SSD1306_WHITE);
        display.setCursor(0, 0);
        display.print(g_sim ? "ECG [SIM]" : "ECG [LIVE]");
        display.setCursor(80, 0);
        display.print(deviceConnected ? "BLE OK" : "BLE --");
        display.drawLine(0, 10, 127, 10, SSD1306_WHITE);

        display.setCursor(0, 18);
        display.setTextSize(2);
        float bpm = g_bpm;
        if (g_leads_off)      display.print("-- BPM");
        else if (bpm <= 0.0f) display.print("-- BPM");
        else { display.print((int)(bpm + 0.5f)); display.print(" BPM"); }

        display.setCursor(0, 46);
        display.setTextSize(1);
        int v = g_verdict;
        if (g_leads_off)           display.print("LEADS DETACHED!");
        else if (v >= 0 && v <= 5) display.print(state_labels[v]);
        
        display.display();
        vTaskDelay(pdMS_TO_TICKS(200));
    }
}

// --- SETUP ---
void setup() {
    Serial.begin(115200);
    pinMode(PIN_AD8232_SDN, OUTPUT);
    digitalWrite(PIN_AD8232_SDN, HIGH);
    pinMode(PIN_LO_PLUS, INPUT);
    pinMode(PIN_LO_MINUS, INPUT);
    pinMode(PIN_DEMO_BTN, INPUT_PULLUP);
    pinMode(PIN_ALERT_LED, OUTPUT);
    
#if PIN_BUZZER >= 0
  #if USE_PASSIVE_PWM
    pinMode(PIN_BUZZER, OUTPUT);
    ledcSetup(0, 2730, 8);
    ledcAttachPin(PIN_BUZZER, 0);
  #else
    pinMode(PIN_BUZZER, OUTPUT);
  #endif
    buz_pin(false);
    buz_pin(true);  delay(120);  buz_pin(false);
#endif
    
    analogReadResolution(12);
    analogSetAttenuation(ADC_11db);

    Wire.begin(21, 22);
    Wire.setClock(400000);
    display.begin(SSD1306_SWITCHCAPVCC, 0x3C);

    // BLE init
    BLEDevice::init("ESP32_ECG_Monitor");
    BLEServer  *pServer  = BLEDevice::createServer();
    pServer->setCallbacks(new MyServerCallbacks());
    BLEService *pService = pServer->createService(SERVICE_UUID);
    pCharacteristic = pService->createCharacteristic(
                        CHARACTERISTIC_UUID,
                        BLECharacteristic::PROPERTY_READ |
                        BLECharacteristic::PROPERTY_NOTIFY);
    pCharacteristic->addDescriptor(new BLE2902());
    pService->start();
    BLEAdvertising *pAdv = BLEDevice::getAdvertising();
    pAdv->addServiceUUID(SERVICE_UUID);
    pAdv->setScanResponse(true);
    pAdv->start();

    start_mode(false);
    xTaskCreatePinnedToCore(oled_task, "oled", 4096, NULL, 1, NULL, 0);
}

// --- MAIN LOOP (Core 1, 250 Hz) ---
void loop() {
    static uint32_t last_us = micros();
    static bool prev_btn = HIGH;
    static uint32_t btn_lockout_ms = 0;
    static bool was_off = false;

    service_alerts();

    if (Serial.available() && Serial.read() == 'T') {
        run_selftest();
        last_us = micros();
        return;
    }

    bool cur_btn = digitalRead(PIN_DEMO_BTN);
    if (prev_btn == HIGH && cur_btn == LOW && (millis() - btn_lockout_ms > 250)) {
        btn_lockout_ms = millis();
        start_mode(!demo_mode);
        last_us = micros();
    }
    prev_btn = cur_btn;

    uint32_t now_us = micros();
    if (now_us - last_us < SAMPLE_PERIOD_US) return;
    if (now_us - last_us > SAMPLE_PERIOD_US * 4) last_us = now_us;
    else                                          last_us += SAMPLE_PERIOD_US;

    float mv;
    if (demo_mode) {
        if (demo_idx >= DEMO_LEN) {
            start_mode(true);
            last_us = micros();
        }
        mv = (float)demo_ecg[demo_idx++] / DEMO_COUNTS_PER_MV;
        g_leads_off = false;
    } else {
        bool off = (digitalRead(PIN_LO_PLUS) == HIGH) || (digitalRead(PIN_LO_MINUS) == HIGH);
        g_leads_off = off;
        if (off) {
            if (!was_off) reset_state();
            was_off = true;
            Serial.print("0.000,0.0,-1,0,0,0\n");
            return;
        }
        if (was_off) { reset_state(); was_off = false; dc_slow = (float)analogRead(PIN_ECG_ADC); }

        int raw = 0;
        for (int i = 0; i < 4; i++) raw += analogRead(PIN_ECG_ADC);
        float raw_f = raw * 0.25f;
        dc_slow += 0.002f * (raw_f - dc_slow);
        mv = (raw_f - dc_slow) / ADC_COUNTS_PER_MV;
    }
    process_sample(mv, true);
}