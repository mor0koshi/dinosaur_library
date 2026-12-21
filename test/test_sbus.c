#include <string.h>

#include "dinosaur_sbus.h"
#include "test.h"

static DMA_HandleTypeDef hdma;
static UART_HandleTypeDef huart5 = {.hdmarx = &hdma};
static UART_HandleTypeDef huart_other = {.hdmarx = &hdma};
static sbus_t sbus;

/* 16ch × 11bit を SBUS のフレーム (25 バイト) に詰める (下位ビットから順に) */
static void pack_frame(const uint16_t ch[16], uint8_t flags, uint8_t f[25]) {
    memset(f, 0, 25);
    f[0] = 0x0F;
    int bit = 0;
    for (int c = 0; c < 16; c++) {
        for (int b = 0; b < 11; b++, bit++) {
            if (ch[c] & (1u << b)) {
                f[1 + bit / 8] |= (uint8_t)(1u << (bit % 8));
            }
        }
    }
    f[23] = flags;
}

/* DMA がバッファの offset バイト目からフレームを書き、UART がアイドルになった、という状況を作る */
static void receive_frame(const uint16_t ch[16], uint8_t flags, int offset) {
    uint8_t f[25];
    pack_frame(ch, flags, f);
    memcpy(&sbus.rxbuf[offset], f, 25);
    HAL_UARTEx_RxEventCallback(&huart5, (uint16_t)(offset + 25));
}

static void all_channels(uint16_t ch[16], uint16_t v) {
    for (int i = 0; i < 16; i++) {
        ch[i] = v;
    }
}

static void test_init_starts_dma(void) {
    hdma.ht_disabled = 0;
    CHECK_EQ(sbus_init(&sbus, &huart5), LIB_OK);
    CHECK_EQ(fake.uart_rx_start_calls, 1);
    CHECK(fake.uart_rx_buf == sbus.rxbuf);
    CHECK_EQ(fake.uart_rx_size, SBUS_RXBUF_LEN);
    CHECK_EQ(hdma.ht_disabled, 1); /* 半分受信の割り込みは切る */
    CHECK_EQ((uintptr_t)sbus.rxbuf % 32, 0); /* D キャッシュの都合で 32 バイト境界 */
    CHECK_EQ(fake.primask, 0);
}

/* Circular だと受信のかけ直しができず、古いフレームを読み続けるので、init で断る */
static void test_init_rejects_circular_dma(void) {
    hdma.Init.Mode = DMA_CIRCULAR;
    CHECK_EQ(sbus_init(&sbus, &huart5), LIB_ERR_IRQ_OFF);
    CHECK_EQ(fake.last_error, LIB_ERR_IRQ_OFF);
    CHECK_EQ(fake.uart_rx_start_calls, 0);
    hdma.Init.Mode = DMA_NORMAL;
}

/* データの途中の 0x0F はヘッダーではない: 末尾のバイトが合わないので読み飛ばし、本物のフレームを読む */
static void test_stray_header_byte_is_skipped(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    ch[5] = 1234;
    sbus_init(&sbus, &huart5);
    memset(sbus.rxbuf, 0xAA, SBUS_RXBUF_LEN);
    sbus.rxbuf[2] = 0x0F;  /* データの途中の 0x0F */
    sbus.rxbuf[26] = 0x77; /* 2 + 24: 末尾として正しくない */
    uint8_t f[25];
    pack_frame(ch, 0, f);
    memcpy(&sbus.rxbuf[30], f, 25);
    HAL_UARTEx_RxEventCallback(&huart5, 64);
    sbus_update(&sbus);
    CHECK_EQ(sbus_frame_count(&sbus), 1);
    CHECK_EQ(sbus_raw(&sbus, 5), 1234);
    CHECK(sbus_ok(&sbus));
}

static void test_only_stray_header_is_not_a_frame(void) {
    sbus_init(&sbus, &huart5);
    memset(sbus.rxbuf, 0xAA, SBUS_RXBUF_LEN);
    sbus.rxbuf[2] = 0x0F;
    HAL_UARTEx_RxEventCallback(&huart5, 64);
    sbus_update(&sbus);
    CHECK_EQ(sbus_frame_count(&sbus), 0);
    CHECK(!sbus_ok(&sbus));
    CHECK_EQ(fake.uart_rx_start_calls, 2); /* 受信はかけ直す */
}

/* SBUS2 の末尾は 0x04 / 0x14 / 0x24 / 0x34 */
static void test_sbus2_end_bytes_are_accepted(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    ch[0] = 1700;
    sbus_init(&sbus, &huart5);
    const uint8_t ends[] = {0x00, 0x04, 0x14, 0x24, 0x34};
    for (unsigned k = 0; k < sizeof ends; k++) {
        uint32_t before = sbus_frame_count(&sbus);
        receive_frame(ch, 0, 0);
        sbus.rxbuf[24] = ends[k];
        HAL_UARTEx_RxEventCallback(&huart5, 25);
        CHECK_EQ(sbus_frame_count(&sbus), before + 2); /* receive_frame の分と、末尾を書き換えた分 */
    }
    sbus_update(&sbus);
    CHECK_EQ(sbus_raw(&sbus, 0), 1700);
}

/* 1 つの UART は 1 つの sbus_t だけが持つ。別の sbus_t で同じ huart を初期化すると、先の登録が消えてしまう */
static void test_init_refuses_second_sbus_for_same_huart(void) {
    static sbus_t second;
    CHECK_EQ(sbus_init(&sbus, &huart5), LIB_OK);
    int aborts = fake.uart_abort_calls;
    CHECK_EQ(sbus_init(&second, &huart5), LIB_ERR_PARAM);
    CHECK_EQ(fake.uart_abort_calls, aborts); /* 先の sbus の受信は止めない */
    CHECK_EQ(fake.last_error, LIB_ERR_PARAM);
    CHECK_EQ(fake.uart_rx_start_calls, 1); /* 2 回目は受信を始めない */
    /* 先に登録した sbus は壊れていない */
    uint16_t ch[16];
    all_channels(ch, 1000);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_EQ(sbus_raw(&sbus, 0), 1000);
    CHECK_EQ(sbus_frame_count(&second), 0);
    /* 同じ sbus_t をもう一度初期化するのはよい */
    CHECK_EQ(sbus_init(&sbus, &huart5), LIB_OK);
}

static void test_init_without_dma_fails(void) {
    static UART_HandleTypeDef no_dma = {.hdmarx = NULL};
    static sbus_t other;
    CHECK_EQ(sbus_init(&other, &no_dma), LIB_ERR_IRQ_OFF);
    CHECK_EQ(fake.uart_rx_start_calls, 0);
}

static void test_init_reports_hal_error(void) {
    fake.uart_rx_ret = HAL_ERROR;
    CHECK_EQ(sbus_init(&sbus, &huart5), LIB_ERR_HAL);
}

static void test_decode_hand_made_frame(void) {
    sbus_init(&sbus, &huart5);
    sbus.rxbuf[0] = 0x0F;
    sbus.rxbuf[1] = 0x23;
    sbus.rxbuf[2] = 0x29; /* 下位 3bit (1) が ch0 の上位、上位 5bit (5) が ch1 の下位 */
    HAL_UARTEx_RxEventCallback(&huart5, 25);
    sbus_update(&sbus);
    CHECK_EQ(sbus_raw(&sbus, 0), 0x123);
    CHECK_EQ(sbus_raw(&sbus, 1), 5);
    CHECK_EQ(sbus_raw(&sbus, 2), 0);
    CHECK_EQ(sbus_frame_count(&sbus), 1);
    CHECK_EQ(fake.uart_rx_start_calls, 2); /* 受信のたびに DMA をかけ直す */
}

static void test_decode_all_channels(void) {
    uint16_t ch[16];
    for (int i = 0; i < 16; i++) {
        ch[i] = (uint16_t)(100 * i + 7);
    }
    sbus_init(&sbus, &huart5);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    for (int i = 0; i < 16; i++) {
        CHECK_EQ(sbus_raw(&sbus, i), 100 * i + 7);
    }
    CHECK_EQ(sbus_raw(&sbus, 16), 0); /* チャンネル番号が範囲外 */
}

static void test_skips_junk_before_header(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    ch[3] = 1500;
    sbus_init(&sbus, &huart5);
    sbus.rxbuf[0] = 0xAA;
    sbus.rxbuf[1] = 0x00;
    sbus.rxbuf[2] = 0x55;
    receive_frame(ch, 0, 3);
    sbus_update(&sbus);
    CHECK_EQ(sbus_raw(&sbus, 3), 1500);
}

static void test_short_receive_is_ignored(void) {
    sbus_init(&sbus, &huart5);
    sbus.rxbuf[0] = 0x0F;
    HAL_UARTEx_RxEventCallback(&huart5, 10); /* 25 バイトに足りない */
    sbus_update(&sbus);
    CHECK_EQ(sbus_frame_count(&sbus), 0);
    CHECK(!sbus_ok(&sbus));
    CHECK_EQ(fake.uart_rx_start_calls, 2); /* 受信はかけ直す */
}

static void test_ok_judgement(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    sbus_init(&sbus, &huart5);
    fake.tick = 5000;
    sbus_update(&sbus);
    CHECK(!sbus_ok(&sbus)); /* まだ 1 フレームも来ていない */

    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK(sbus_ok(&sbus));

    fake.tick = 5199;
    sbus_update(&sbus);
    CHECK(sbus_ok(&sbus)); /* 199ms ならまだ OK */
    fake.tick = 5200;
    sbus_update(&sbus);
    CHECK(!sbus_ok(&sbus)); /* 200ms 空いたら NG (コネクタ抜け) */

    receive_frame(ch, 0x08, 0); /* フェイルセーフ (送信機の電源 OFF) */
    sbus_update(&sbus);
    CHECK(!sbus_ok(&sbus));

    receive_frame(ch, 0x04, 0); /* フレーム落ちだけなら OK のまま (ノイズで立つ) */
    sbus_update(&sbus);
    CHECK(sbus_ok(&sbus));
    CHECK_EQ(fake.primask, 0);
}

static void test_values_change_only_on_update(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    ch[0] = 1680;
    sbus_init(&sbus, &huart5);
    receive_frame(ch, 0, 0);
    CHECK_EQ(sbus_raw(&sbus, 0), 0); /* sbus_update を呼ぶまでは前の値 */
    sbus_update(&sbus);
    CHECK_EQ(sbus_raw(&sbus, 0), 1680);
}

static void test_stick_conversion(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    ch[0] = 1680;
    ch[1] = 368;
    ch[2] = 1050;
    ch[3] = 1051;
    ch[4] = 998;
    ch[5] = 2000;
    ch[6] = 0;
    ch[7] = 1352;
    sbus_init(&sbus, &huart5);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_NEAR(sbus_stick(&sbus, 0), 1.0f, 1e-6);
    CHECK_NEAR(sbus_stick(&sbus, 1), -1.0f, 1e-6);
    CHECK(sbus_stick(&sbus, 2) == 0.0f);  /* 中立 +26 までは 0 */
    CHECK_NEAR(sbus_stick(&sbus, 3), 27.0f / 656.0f, 1e-6);
    CHECK(sbus_stick(&sbus, 4) == 0.0f);  /* 中立 -26 までは 0 */
    CHECK_NEAR(sbus_stick(&sbus, 5), 1.0f, 1e-6); /* 範囲の外は頭打ち */
    CHECK_NEAR(sbus_stick(&sbus, 6), -1.0f, 1e-6);
    CHECK_NEAR(sbus_stick(&sbus, 7), 0.5f, 1e-6); /* 328 / 656 */
    CHECK(sbus_stick(&sbus, 16) == 0.0f);  /* チャンネル番号が範囲外 */
}

static void test_stick_asymmetric_range(void) {
    uint16_t ch[16];
    all_channels(ch, 1000);
    ch[0] = 1811;
    ch[1] = 172;
    ch[2] = 1405;
    sbus_init(&sbus, &huart5);
    sbus_set_stick_range(&sbus, 172, 1000, 1811); /* 中立の上下で幅が違う送信機 */
    sbus_set_deadband(&sbus, 0);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_NEAR(sbus_stick(&sbus, 0), 1.0f, 1e-6);
    CHECK_NEAR(sbus_stick(&sbus, 1), -1.0f, 1e-6);
    CHECK(sbus_stick(&sbus, 3) == 0.0f);   /* 中立はちょうど 0 */
    CHECK_NEAR(sbus_stick(&sbus, 2), 405.0f / 811.0f, 1e-6);
}

static void test_switches(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    ch[0] = 1680;
    ch[1] = 368;
    ch[2] = 1353;
    ch[3] = 1352;
    ch[4] = 695;
    ch[5] = 696;
    sbus_init(&sbus, &huart5);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_EQ(sbus_switch3(&sbus, 0), 1); /* 生の値が大きいほうが +1 */
    CHECK_EQ(sbus_switch3(&sbus, 1), -1);
    CHECK_EQ(sbus_switch3(&sbus, 6), 0); /* 中立 */
    CHECK_EQ(sbus_switch3(&sbus, 2), 1); /* 上の境目は (1024 + 1680) / 2 = 1352 */
    CHECK_EQ(sbus_switch3(&sbus, 3), 0);
    CHECK_EQ(sbus_switch3(&sbus, 4), -1); /* 下の境目は (368 + 1024) / 2 = 696 */
    CHECK_EQ(sbus_switch3(&sbus, 5), 0);
    CHECK_EQ(sbus_switch2(&sbus, 0), 1);
    CHECK_EQ(sbus_switch2(&sbus, 1), 0);
    CHECK_EQ(sbus_switch2(&sbus, 6), 0); /* 中立ちょうどは 0 */
}

static void test_values_are_zero_when_not_ok(void) {
    uint16_t ch[16];
    all_channels(ch, 1680);
    sbus_init(&sbus, &huart5);
    receive_frame(ch, 0x08, 0); /* フェイルセーフ */
    sbus_update(&sbus);
    CHECK(!sbus_ok(&sbus));
    CHECK(sbus_stick(&sbus, 0) == 0.0f);
    CHECK_EQ(sbus_switch2(&sbus, 0), 0);
    CHECK_EQ(sbus_switch3(&sbus, 0), 0);
    CHECK_EQ(sbus_raw(&sbus, 0), 1680); /* 生の値はそのまま */
}

static int hook_events, hook_errors;

/* ライブラリの weak な hook をテスト側で上書きして、呼ばれたことを数える */
void uart_rx_event_hook(UART_HandleTypeDef *huart, uint16_t size) {
    (void)huart;
    (void)size;
    hook_events++;
}

void uart_error_hook(UART_HandleTypeDef *huart) {
    (void)huart;
    hook_errors++;
}

static void test_error_restarts_rx(void) {
    sbus_init(&sbus, &huart5);
    HAL_UART_ErrorCallback(&huart5);
    CHECK_EQ(fake.uart_rx_start_calls, 2);
    CHECK_EQ(sbus_error_count(&sbus), 1);
}

static void test_other_uart_goes_to_hooks(void) {
    hook_events = hook_errors = 0;
    sbus_init(&sbus, &huart5);
    HAL_UARTEx_RxEventCallback(&huart_other, 10);
    HAL_UART_ErrorCallback(&huart_other);
    CHECK_EQ(hook_events, 1);
    CHECK_EQ(hook_errors, 1);
    CHECK_EQ(fake.uart_rx_start_calls, 1); /* SBUS のほうは再開しない */
}

static void test_bad_settings_are_rejected(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    ch[0] = 1352; /* 初期値の範囲なら 0.5 */
    ch[1] = 1050; /* 初期値の不感帯 (26) の内側なので 0 */
    sbus_init(&sbus, &huart5);
    sbus_set_stick_range(&sbus, 1000, 500, 1600); /* 最小 < 中立 < 最大 になっていない */
    CHECK_EQ(fake.last_error, LIB_ERR_PARAM);
    sbus_set_stick_range(&sbus, 368, 1024, 2048); /* SBUS の値 (0〜2047) の外 */
    sbus_set_deadband(&sbus, -1);
    sbus_set_channel_range(&sbus, 16, 368, 1024, 1680); /* ch は 0〜15 */
    sbus_set_channel_range(&sbus, -1, 368, 1024, 1680);
    sbus_set_channel_range(&sbus, 0, 1024, 1024, 1680);
    sbus_set_channel_deadband(&sbus, 1, -1);
    sbus_set_channel_deadband(&sbus, 16, 10);
    CHECK_EQ(fake.error_count, 8);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_NEAR(sbus_stick(&sbus, 0), 0.5f, 1e-6); /* どれも変わっていない */
    CHECK(sbus_stick(&sbus, 1) == 0.0f);
    CHECK_EQ(sbus_init(NULL, &huart5), LIB_ERR_PARAM);
    sbus_update(NULL);
    CHECK(!sbus_ok(NULL));
    CHECK(sbus_stick(NULL, 0) == 0.0f);
    CHECK_EQ(sbus_raw(NULL, 0), 0);
    CHECK_EQ(sbus_frame_count(NULL), 0);
    sbus_set_channel_range(NULL, 0, 368, 1024, 1680);
    sbus_set_channel_deadband(NULL, 0, 10);
}

/* 壊れかけのプロポ: ch1 だけ中立が 1040 にずれ、端も 400 / 1600 までしか出ない。ch1 だけ直す */
static void test_channel_range_fixes_one_stick(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    sbus_init(&sbus, &huart5);
    sbus_set_channel_range(&sbus, 1, 400, 1040, 1600);

    ch[0] = 1100;
    ch[1] = 1100;
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_NEAR(sbus_stick(&sbus, 0), 76.0f / 656.0f, 1e-6); /* ほかの ch は初期値のまま: 76 / 656 */
    CHECK_NEAR(sbus_stick(&sbus, 1), 60.0f / 560.0f, 1e-6); /* ch1 は直した値で: 60 / 560 */

    ch[1] = 1040;
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK(sbus_stick(&sbus, 1) == 0.0f); /* ずれた中立がちょうど 0 */

    ch[1] = 1600;
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_NEAR(sbus_stick(&sbus, 1), 1.0f, 1e-6); /* 端まで倒せば ±1.0 になる */

    ch[1] = 400;
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_NEAR(sbus_stick(&sbus, 1), -1.0f, 1e-6);
}

/* スイッチの境目も、その ch の範囲から決まる */
static void test_channel_range_moves_switch_thresholds(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    ch[0] = 1321;
    ch[1] = 1321;
    ch[2] = 719;
    ch[3] = 1030;
    sbus_init(&sbus, &huart5);
    sbus_set_channel_range(&sbus, 1, 400, 1040, 1600); /* 上の境目 1320、下の境目 720 */
    sbus_set_channel_range(&sbus, 2, 400, 1040, 1600);
    sbus_set_channel_range(&sbus, 3, 400, 1040, 1600);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_EQ(sbus_switch3(&sbus, 0), 0); /* 初期値の境目は 1352 */
    CHECK_EQ(sbus_switch3(&sbus, 1), 1);
    CHECK_EQ(sbus_switch3(&sbus, 2), -1);
    CHECK_EQ(sbus_switch2(&sbus, 3), 0); /* 2 段スイッチの境目は中立 (1040) */
    CHECK_EQ(sbus_switch2(&sbus, 0), 1);
}

/* 中立のあたりで値がふらつく ch だけ、不感帯を広げる */
static void test_channel_deadband(void) {
    uint16_t ch[16];
    all_channels(ch, 1074); /* 中立 + 50 */
    sbus_init(&sbus, &huart5);
    sbus_set_channel_deadband(&sbus, 3, 60);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK(sbus_stick(&sbus, 3) == 0.0f);
    CHECK_NEAR(sbus_stick(&sbus, 0), 50.0f / 656.0f, 1e-6); /* ほかの ch は 26 のまま: 50 / 656 */
}

/* 全体の設定 (sbus_set_stick_range / sbus_set_deadband) は全部の ch を上書きする。ch ごとの設定はそのあとに書く */
static void test_global_settings_overwrite_all_channels(void) {
    uint16_t ch[16];
    all_channels(ch, 1100);
    sbus_init(&sbus, &huart5);
    sbus_set_channel_range(&sbus, 1, 400, 1040, 1600);
    sbus_set_channel_deadband(&sbus, 1, 200);
    sbus_set_stick_range(&sbus, 300, 1100, 1900);
    sbus_set_deadband(&sbus, 0);
    ch[0] = 1500;
    ch[1] = 1500;
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK_NEAR(sbus_stick(&sbus, 0), 0.5f, 1e-6); /* 400 / 800 */
    CHECK_NEAR(sbus_stick(&sbus, 1), 0.5f, 1e-6);
}

/* 講習 04 のコードで、自分のバッファに受信を始めていた。止めて、ライブラリのバッファで受信し直す */
static void test_init_takes_over_running_reception(void) {
    static uint8_t user_buf[25];
    static UART_HandleTypeDef h = {.hdmarx = &hdma};
    static sbus_t s2;
    HAL_UARTEx_ReceiveToIdle_DMA(&h, user_buf, sizeof user_buf);
    CHECK_EQ(sbus_init(&s2, &h), LIB_OK);
    CHECK_EQ(fake.uart_abort_calls, 1);
    CHECK(fake.uart_rx_buf == s2.rxbuf);
    CHECK_EQ(h.RxState, HAL_UART_STATE_BUSY_RX);
}

/* 受信のかけ直しに失敗しても、sbus_update でもう一度かけ直す (リセットするまで受信が止まったままにしない) */
static void test_update_retries_failed_restart(void) {
    uint16_t ch[16];
    all_channels(ch, 1024);
    sbus_init(&sbus, &huart5);
    fake.uart_rx_ret = HAL_ERROR;
    HAL_UART_ErrorCallback(&huart5); /* かけ直しに失敗 */
    int starts = fake.uart_rx_start_calls;
    sbus_update(&sbus); /* まだ失敗する */
    CHECK_EQ(fake.uart_rx_start_calls, starts + 1);
    fake.uart_rx_ret = HAL_OK;
    sbus_update(&sbus); /* 今度は成功 */
    CHECK_EQ(fake.uart_rx_start_calls, starts + 2);
    sbus_update(&sbus); /* 成功したら、もうかけ直さない */
    CHECK_EQ(fake.uart_rx_start_calls, starts + 2);
    receive_frame(ch, 0, 0);
    sbus_update(&sbus);
    CHECK(sbus_ok(&sbus));
    CHECK_EQ(fake.primask, 0);
}

static void test_restart_failure_is_reported(void) {
    sbus_init(&sbus, &huart5);
    fake.uart_rx_ret = HAL_ERROR;
    HAL_UARTEx_RxEventCallback(&huart5, 25);
    CHECK_EQ(fake.last_error, LIB_ERR_HAL);
    fake.error_count = 0;
    HAL_UART_ErrorCallback(&huart5);
    CHECK_EQ(fake.error_count, 1);
    CHECK_EQ(fake.last_error, LIB_ERR_HAL);
}

int main(void) {
    RUN(test_init_starts_dma);
    RUN(test_init_rejects_circular_dma);
    RUN(test_stray_header_byte_is_skipped);
    RUN(test_only_stray_header_is_not_a_frame);
    RUN(test_sbus2_end_bytes_are_accepted);
    RUN(test_init_refuses_second_sbus_for_same_huart);
    RUN(test_init_without_dma_fails);
    RUN(test_init_reports_hal_error);
    RUN(test_decode_hand_made_frame);
    RUN(test_decode_all_channels);
    RUN(test_skips_junk_before_header);
    RUN(test_short_receive_is_ignored);
    RUN(test_ok_judgement);
    RUN(test_values_change_only_on_update);
    RUN(test_stick_conversion);
    RUN(test_stick_asymmetric_range);
    RUN(test_switches);
    RUN(test_values_are_zero_when_not_ok);
    RUN(test_error_restarts_rx);
    RUN(test_other_uart_goes_to_hooks);
    RUN(test_restart_failure_is_reported);
    RUN(test_channel_range_fixes_one_stick);
    RUN(test_channel_range_moves_switch_thresholds);
    RUN(test_channel_deadband);
    RUN(test_global_settings_overwrite_all_channels);
    RUN(test_init_takes_over_running_reception);
    RUN(test_update_retries_failed_restart);
    RUN(test_bad_settings_are_rejected);
    return TEST_RESULT();
}
