#include <stdio.h>
#include <string.h>

#include "audio.h"
#include "board_config.h"
#include "camera.h"
#include "display.h"
#include "driver/gpio.h"
#include "esp_event.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_netif.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "img_converters.h"
#include <stdlib.h>
#include "freertos/FreeRTOS.h"
#include "freertos/event_groups.h"
#include "freertos/task.h"
#include "nvs_flash.h"
#include "ws.h"

static const char *TAG = "app";
static EventGroupHandle_t s_wifi_eg;
#define WIFI_CONNECTED_BIT BIT0

static void log_heap(const char *stage)
{
    ESP_LOGI(TAG, "%s: internal free=%u largest=%u psram=%u", stage,
             (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
             (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL),
             (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
}

static void wifi_handler(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    if (base == WIFI_EVENT && id == WIFI_EVENT_STA_START) {
        esp_wifi_connect();
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED) {
        xEventGroupClearBits(s_wifi_eg, WIFI_CONNECTED_BIT);
        esp_wifi_connect();
    } else if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        ip_event_got_ip_t *ev = (ip_event_got_ip_t *)data;
        ESP_LOGI(TAG, "got ip: " IPSTR, IP2STR(&ev->ip_info.ip));
        xEventGroupSetBits(s_wifi_eg, WIFI_CONNECTED_BIT);
    }
}

static void wifi_init(void)
{
    s_wifi_eg = xEventGroupCreate();
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    esp_netif_create_default_wifi_sta();

    wifi_init_config_t init_cfg = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&init_cfg));
    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, wifi_handler, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, IP_EVENT_STA_GOT_IP, wifi_handler, NULL));

    wifi_config_t wifi_cfg = {0};
    strlcpy((char *)wifi_cfg.sta.ssid, CONFIG_LAB5_WIFI_SSID, sizeof(wifi_cfg.sta.ssid));
    strlcpy((char *)wifi_cfg.sta.password, CONFIG_LAB5_WIFI_PASSWORD, sizeof(wifi_cfg.sta.password));
    wifi_cfg.sta.threshold.authmode = WIFI_AUTH_WPA2_PSK;
    // 可选：锁定指定 AP（CONFIG_LAB5_WIFI_BSSID 留空则自动选择），
    // 避免连到另一个不同网段的中继 BSSID
    const char *bssid_str = CONFIG_LAB5_WIFI_BSSID;
    if (bssid_str != NULL && bssid_str[0] != '\0') {
        unsigned int b[6] = {0};
        if (sscanf(bssid_str, "%x:%x:%x:%x:%x:%x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) == 6) {
            for (int i = 0; i < 6; i++) {
                wifi_cfg.sta.bssid[i] = (uint8_t)b[i];
            }
            wifi_cfg.sta.bssid_set = true;
            ESP_LOGI(TAG, "locking AP bssid=%s", bssid_str);
        } else {
            ESP_LOGW(TAG, "invalid CONFIG_LAB5_WIFI_BSSID: %s", bssid_str);
        }
    }

    ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_STA));
    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_STA, &wifi_cfg));
    ESP_ERROR_CHECK(esp_wifi_start());
    // 关闭省电模式：避免周期性休眠造成 WebSocket 掉线重连
    ESP_ERROR_CHECK(esp_wifi_set_ps(WIFI_PS_NONE));
    ESP_LOGI(TAG, "connecting wifi ssid=%s", CONFIG_LAB5_WIFI_SSID);
}

// 设备标识用 MAC，保证每台设备在网关侧有稳定身份（网关日志与指标按它区分设备）
#ifndef LAB5_SHARED_SECRET
#define LAB5_SHARED_SECRET ""
#endif

// 协议版本：网关按它决定是否下发 capture（1.0 设备不支持）
#define LAB5_PROTOCOL_VERSION "1.1"

// 播放缓冲排空后上报 playback_done 的最小字节数（约 0.2 s 音频）
#define PLAYBACK_DONE_MIN_BYTES 6400

static char s_hello[192];

static void build_hello(void)
{
    uint8_t mac[6] = {0};
    esp_read_mac(mac, ESP_MAC_WIFI_STA);
    snprintf(s_hello, sizeof(s_hello),
             "{\"type\":\"hello\",\"device\":\"esp32s3\","
             "\"deviceId\":\"esp32s3-%02x%02x%02x%02x%02x%02x\","
             "\"secret\":\"%s\",\"version\":\"" LAB5_PROTOCOL_VERSION "\","
             "\"sample_rate\":16000}",
             mac[0], mac[1], mac[2], mac[3], mac[4], mac[5], LAB5_SHARED_SECRET);
}

static void audio_rx_task(void *arg)
{
    uint8_t buf[640];  // 20 ms @ 16 kHz / 16 bit / mono
    while (true) {
        int n = audio_read(buf, sizeof(buf));
        if (n > 0) {
            if (ws_take_hello()) {
                ws_send_text(s_hello);
            }
            if (ws_connected()) {
                ws_send_audio(buf, n);
            }
        } else {
            vTaskDelay(pdMS_TO_TICKS(10));
        }
    }
}

static void audio_tx_task(void *arg)
{
    uint8_t buf[640];
    bool played = false;
    size_t bytes_since = 0;
    while (true) {
        int n = audio_fetch(buf, sizeof(buf), 100);
        if (n > 0) {
            audio_write(buf, n);
            played = true;
            bytes_since += n;
            continue;
        }
        // 播放缓冲已排空：应通知网关恢复上行麦克风（半双工，避免喇叭回声误触发）
        static int64_t last_dbg;
        if (ws_tts_active() && esp_timer_get_time() - last_dbg > 1000000) {
            last_dbg = esp_timer_get_time();
            ESP_LOGI(TAG, "f3 wait: played=%d bytes_since=%u", (int)played, (unsigned)bytes_since);
        }
        if (played && bytes_since >= PLAYBACK_DONE_MIN_BYTES && ws_tts_active()) {
            // 播放缓冲已排空：通知网关恢复上行，避免半双工一直等静音超时
            if (ws_send_text("{\"type\":\"playback_done\"}")) {
                ws_clear_tts_active();   // 发送成功才清标记，保证每轮只上报一次
            }
        }
        played = false;
        if (!ws_tts_active()) {
            // 仅在本轮播报结束后清零；中途欠载不清零，否则最终排空时计数不足会漏报
            bytes_since = 0;
        }
    }
}

static bool grab_jpeg(uint8_t **jpg, size_t *jpg_len)
{
    camera_fb_t *fb = camera_grab();
    if (fb == NULL) {
        ESP_LOGE(TAG, "camera_grab failed (lock/queue)");
        return false;
    }
    ESP_LOGI(TAG, "camera frame: %ux%u fmt=%d len=%u", fb->width, fb->height,
             (int)fb->format, (unsigned)fb->len);
    bool ok = frame2jpg(fb, 80, jpg, jpg_len);
    camera_release(fb);
    ESP_LOGI(TAG, "frame2jpg ok=%d jpg_len=%u", (int)ok, (unsigned)(ok ? *jpg_len : 0));
    return ok && *jpg != NULL;
}

static void capture_and_ask(void)
{
    // 长按兜底：抓 JPEG → 上传 → 用固定问题走一次视觉问答
    display_two("CAMERA", "capture & ask");
    uint8_t *jpg = NULL;
    size_t jpg_len = 0;
    if (!grab_jpeg(&jpg, &jpg_len)) {
        display_text("camera/jpeg failed");
        return;
    }
    ESP_LOGI(TAG, "capture_and_ask: jpg=%u bytes, ws_connected=%d", (unsigned)jpg_len, (int)ws_connected());
    ws_send_image(jpg, jpg_len);
    free(jpg);
    // 图片已带 base64 发出，再发问题文本；网关会取 pending_image 走视觉模型
    ws_send_text("{\"type\":\"text\",\"text\":\"看看这是什么\"}");
    display_state("THINKING");
    display_text("图片已上传，等待回答");
}

// 由网关按语音意图触发：只回传图片，问题文本网关已经拿到
void app_capture_for_vision(void)
{
    display_two("CAMERA", "vision capture");
    ESP_LOGI(TAG, "vision capture start, ws_connected=%d", (int)ws_connected());
    uint8_t *jpg = NULL;
    size_t jpg_len = 0;
    if (!grab_jpeg(&jpg, &jpg_len)) {
        display_text("camera/jpeg failed");
        return;
    }
    ESP_LOGI(TAG, "vision capture: jpg=%u bytes", (unsigned)jpg_len);
    ws_send_image(jpg, jpg_len);
    free(jpg);
    display_state("THINKING");
    display_text("图片已发送，等待模型回答");
}

static void capture_ask_task(void *arg)
{
    capture_and_ask();
    vTaskDelete(NULL);
}

static void preview_task(void *arg)
{
    while (true) {
        camera_fb_t *fb = camera_grab();
        if (fb != NULL) {
            display_preview_frame(fb->buf, fb->width, fb->height);
            camera_release(fb);
        }
        vTaskDelay(pdMS_TO_TICKS(500));  // 每 0.5 秒刷新一帧预览，降低 SPI 与 CPU 占用
    }
}

// 实测：音量− = GPIO9，音量+ = GPIO11（GPIO11 不稳定，故只用音量− 作按键）
// 本板没有可靠的独立 BOOT 键，音量− 短按打断、长按拍照
static const gpio_num_t k_keys[] = {GPIO_NUM_9};
// 长按阈值取 1.2 s：短按打断通常在 0.3~0.8 s 松手，避免误触发拍照
#define LONG_PRESS_MS 1200

static void button_task(void *arg)
{
    const int n = sizeof(k_keys) / sizeof(k_keys[0]);
    bool pressed[2] = {false, false};
    int64_t t0[2] = {0, 0};
    for (int i = 0; i < n; i++) {
        gpio_config_t cfg = {
            .pin_bit_mask = 1ULL << k_keys[i],
            .mode = GPIO_MODE_INPUT,
            .pull_up_en = GPIO_PULLUP_ENABLE,
        };
        gpio_config(&cfg);
    }

    while (true) {
        for (int i = 0; i < n; i++) {
            int level = gpio_get_level(k_keys[i]);
            if (level == 0 && !pressed[i]) {
                pressed[i] = true;
                t0[i] = esp_timer_get_time();
            } else if (level == 1 && pressed[i]) {
                pressed[i] = false;
                int64_t held_ms = (esp_timer_get_time() - t0[i]) / 1000;
                if (held_ms > LONG_PRESS_MS) {
                    ESP_LOGI(TAG, "long press(GPIO%d) -> camera", (int)k_keys[i]);
                    // JPEG 编码占用栈较大，放到独立任务里跑，避免撑爆按键任务栈
                    if (xTaskCreate(capture_ask_task, "capture_ask", 8192, NULL, 5, NULL) != pdPASS) {
                        display_text("capture task failed");
                    }
                } else {
                    ESP_LOGI(TAG, "short press(GPIO%d) -> abort", (int)k_keys[i]);
                    ws_send_text("{\"type\":\"abort\"}");
                }
            }
        }
        vTaskDelay(pdMS_TO_TICKS(20));
    }
}

void app_main(void)
{
    ESP_ERROR_CHECK(nvs_flash_init());
    build_hello();
    log_heap("after nvs");
    display_init();
    log_heap("after display");
    display_state("BOOT");
    display_text("init audio...");

    ESP_ERROR_CHECK(audio_init());
    log_heap("after audio");
    display_text("init camera...");
    if (camera_init() == ESP_OK) {
        xTaskCreate(preview_task, "preview", 4096, NULL, 2, NULL);
    } else {
        ESP_LOGW(TAG, "camera unavailable, preview disabled");
    }
    log_heap("after camera");

    display_two("WIFI", "connecting...");
    log_heap("before wifi");
    wifi_init();
    xEventGroupWaitBits(s_wifi_eg, WIFI_CONNECTED_BIT, pdFALSE, pdTRUE, portMAX_DELAY);
    display_two("ONLINE", CONFIG_LAB5_SERVER_URI);

    ws_start();
    xTaskCreate(audio_rx_task, "audio_rx", 4096, NULL, 5, NULL);
    xTaskCreate(audio_tx_task, "audio_tx", 4096, NULL, 6, NULL);
    xTaskCreate(button_task, "button", 4096, NULL, 4, NULL);
    ESP_LOGI(TAG, "lab5 client started");
}
