/*
 * Copyright (c) 2026 ZPlatform contributors
 * SPDX-License-Identifier: Apache-2.0
 *
 * LP-CC2652RB console demo: banner, LED blink, button hold.
 */

#include <zephyr/kernel.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/sys/printk.h>
#include <zephyr/devicetree.h>

#include <zplatform/info.h>
#include <zplatform/brand.h>

#if DT_NODE_EXISTS(DT_ALIAS(led0))
static const struct gpio_dt_spec led = GPIO_DT_SPEC_GET(DT_ALIAS(led0), gpios);
#endif

#if DT_NODE_EXISTS(DT_ALIAS(sw0))
static const struct gpio_dt_spec button = GPIO_DT_SPEC_GET(DT_ALIAS(sw0), gpios);
#endif

int main(void)
{
	struct zplatform_sys_info info;

	printk("========================================\n");
	printk(" %s\n", ZPLATFORM_BRAND_NAME);
	printk(" %s\n", ZPLATFORM_BRAND_TAGLINE);
	if (zplatform_get_sys_info(&info) == 0) {
		printk(" %s\n", info.board);
	}
	printk(" %s\n", ZPLATFORM_BRAND_IMPACT);
	printk("========================================\n\n");

	printk("ZPlatform Demo\n");
	printk(" [PASS] Boot\n");
	printk(" [PASS] Console\n");
	zplatform_print_banner();

#if DT_NODE_EXISTS(DT_ALIAS(led0))
	if (gpio_is_ready_dt(&led) &&
	    gpio_pin_configure_dt(&led, GPIO_OUTPUT_INACTIVE) == 0) {
		printk(" [PASS] LED (led0)\n");
	} else {
		printk(" [FAIL] LED configure\n");
	}
#endif

#if DT_NODE_EXISTS(DT_ALIAS(sw0))
	if (gpio_is_ready_dt(&button) &&
	    gpio_pin_configure_dt(&button, GPIO_INPUT) == 0) {
		printk(" [PASS] BUTTON (sw0)\n");
	} else {
		printk(" [FAIL] BUTTON configure\n");
	}
#endif

	printk("ZPlatform ready\n");

	while (1) {
#if DT_NODE_EXISTS(DT_ALIAS(led0))
		bool pressed = false;

#if DT_NODE_EXISTS(DT_ALIAS(sw0))
		if (gpio_is_ready_dt(&button)) {
			pressed = gpio_pin_get_dt(&button) != 0;
		}
#endif
		if (pressed) {
			gpio_pin_set_dt(&led, 1);
		} else {
			gpio_pin_toggle_dt(&led);
		}
#endif
		k_msleep(250);
	}

	return 0;
}
