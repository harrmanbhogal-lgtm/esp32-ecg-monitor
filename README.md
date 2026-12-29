# Real-Time ESP32 ECG Arrhythmia Monitor & AI Clinical Suite

A dual-core, 250 Hz biomedical ECG monitoring system built on the ESP32 and AD8232 analog front-end, featuring on-device DSP, a 3D Web Bluetooth heart visualizer, and a MATLAB LSTM clinical dashboard with automated PDF reporting.

## System Architecture

1. **Embedded Firmware (`firmware/`):** Samples ECG at 250 Hz on Core 1, applies digital IIR filtering and real-time R-peak/beat classification, drives an SSD1306 OLED on Core 0, triggers LED/buzzer alerts, and streams telemetry simultaneously over USB Serial (115200 baud) and BLE.
2. **3D Web Dashboard (`web-dashboard/`):** A browser-based Three.js anatomical heart model that connects directly to the ESP32 via the Web Bluetooth API, synchronizing 3D cardiac contraction, conduction system pulses, and a live ECG trace to the patient's heart rate.
3. **MATLAB AI & Clinical Suite (`matlab-ai/`):** Uses an LSTM neural network trained on 30-beat BPM sequences to classify rhythms (`Normal`, `Bradycardia`, `Tachycardia`, `Arrhythmia`), computes HRV metrics (SDNN, RMSSD, pNN50), renders a Poincaré plot & FFT spectrum, and exports a 2-page clinical PDF report.

---

## Hardware & Pinout

| Component | Pin | ESP32 GPIO | Notes |
| :--- | :--- | :--- | :--- |
| **AD8232** | OUTPUT | GPIO 34 | ADC1_CH6 (12-bit, 11dB attenuation) |
| **AD8232** | LO+ / LO- | GPIO 32 / 33 | Leads-off detection |
| **AD8232** | SDN | GPIO 25 | Active HIGH shutdown control |
| **SSD1306 OLED** | SDA / SCL | GPIO 21 / 22 | I2C at 400 kHz (`0x3C`) |
| **Buzzer** | SIG | GPIO 27 | Active-low (configurable PWM) |
| **Alert LED** | ANODE | GPIO 2 | Onboard / external alert indicator |
| **Mode Button** | SW | GPIO 0 | BOOT button toggles Live / Sim mode |

---

## Serial & BLE Packet Format

Streamed at 250 Hz (`115200` baud over Serial, and BLE Characteristic `beb5483e-36e1-4688-b7f5-ea07361b26a8`):

## Dataset & References
ECG reference waveforms and arrhythmia validation data were sourced from the [MIT-BIH Arrhythmia Database](https://physionet.org/content/mitdb/) on PhysioNet:
* Moody, G., & Mark, R. (2005). *MIT-BIH Arrhythmia Database* (version 1.0.0). PhysioNet. https://doi.org/10.13026/C2F305
* Moody, G. B., & Mark, R. G. (2001). The impact of the MIT-BIH Arrhythmia Database. *IEEE Engineering in Medicine and Biology Magazine*, 20(3), 45–50.

## Screenshots

### 3D Web Bluetooth Heart Visualizer
![3D Heart Visualizer](assets/web-dashboard.png)

### MATLAB AI Clinical Dashboard
![MATLAB Dashboard](assets/matlab-dashboard.png)

### Hardware Setup (ESP32 + AD8232 + OLED)
![Hardware Setup](assets/hardware-setup.jpg)
```text
<filtered_mV>,<bpm>,<verdict>,<beat_flag>,<lag_samples>,<rr_ms>