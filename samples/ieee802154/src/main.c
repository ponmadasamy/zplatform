/*
 * Copyright (c) 2026 ZPlatform contributors
 * SPDX-License-Identifier: Apache-2.0
 *
 * IEEE 802.15.4 radio bring-up. Uses RAW_MODE so the TI CC2652 driver can
 * be exercised without the full MAC / IPv6 stack.
 */

#include <zephyr/kernel.h>
#include <zephyr/device.h>
#include <zephyr/devicetree.h>
#include <zephyr/sys/printk.h>
#include <zephyr/net/net_pkt.h>
#include <zephyr/net/ieee802154_radio.h>
#include <zephyr/net/ieee802154_pkt.h>

#define RADIO_CHANNEL    15
#define ED_SCAN_MS       8
#define PAN_ID           0x2A2A
#define SHORT_ADDR       0xC252
#define TX_RETRY_COUNT   5
#define TX_RETRY_DELAY_MS 20

#if !DT_HAS_CHOSEN(zephyr_ieee802154)
int main(void)
{
	printk("IEEE 802.15.4 sample\n");
	printk("[SKIP] zephyr,ieee802154 not in DeviceTree\n");
	return 0;
}
#else

static const struct device *const radio_dev =
	DEVICE_DT_GET(DT_CHOSEN(zephyr_ieee802154));
static const struct ieee802154_radio_api *radio_api;

static K_SEM_DEFINE(ed_done, 0, 1);
static int16_t ed_rssi = IEEE802154_MAC_RSSI_DBM_UNDEFINED;
static uint32_t rx_count;
static uint8_t tx_seq;

int net_recv_data(struct net_if *iface, struct net_pkt *pkt)
{
	ARG_UNUSED(iface);

	rx_count++;
	printk("RX len=%u rssi=%d lqi=%u\n",
	       (unsigned int)net_pkt_get_len(pkt),
	       net_pkt_ieee802154_rssi_dbm(pkt),
	       net_pkt_ieee802154_lqi(pkt));
	net_pkt_unref(pkt);
	return 0;
}

enum net_verdict ieee802154_handle_ack(struct net_if *iface, struct net_pkt *pkt)
{
	ARG_UNUSED(iface);
	ARG_UNUSED(pkt);
	return NET_CONTINUE;
}

static void ed_scan_done(const struct device *dev, int16_t max_ed)
{
	ARG_UNUSED(dev);
	ed_rssi = max_ed;
	k_sem_give(&ed_done);
}

static int resume_rx(uint16_t channel)
{
	int ret;

	/* ED scan stops the receiver; bounce channel so RX is posted again. */
	ret = radio_api->set_channel(radio_dev, channel == 11 ? 12 : 11);
	if (ret < 0) {
		return ret;
	}
	return radio_api->set_channel(radio_dev, channel);
}

static int transmit_once(uint8_t seq)
{
	struct net_pkt *pkt;
	/* Data, dest short broadcast, no source address. FCS is added by HW. */
	uint8_t frame[9] = {
		0x01, 0x08,
		0x00,
		PAN_ID & 0xff, PAN_ID >> 8,
		0xff, 0xff,
		'Z', 'P',
	};
	int ret;

	frame[2] = seq;
	pkt = net_pkt_alloc_with_buffer(NULL, sizeof(frame),
					NET_AF_UNSPEC, 0, K_MSEC(100));
	if (pkt == NULL) {
		return -ENOMEM;
	}
	if (net_pkt_write(pkt, frame, sizeof(frame)) < 0) {
		net_pkt_unref(pkt);
		return -EIO;
	}

	/* TI CC13xx/CC26xx driver accepts CSMA-CA only. */
	ret = radio_api->tx(radio_dev, IEEE802154_TX_MODE_CSMA_CA,
			    pkt, pkt->buffer);
	net_pkt_unref(pkt);
	return ret;
}

static int transmit_probe(void)
{
	uint8_t seq = tx_seq++;
	int ret = -EIO;

	/*
	 * The CC2652 driver reports CSMA channel-access failure as -EIO.
	 * Retry the same sequence after a short gap so a busy 2.4 GHz
	 * window does not drop the periodic probe.
	 */
	for (int attempt = 0; attempt < TX_RETRY_COUNT; attempt++) {
		ret = transmit_once(seq);
		if (ret == 0) {
			return 0;
		}
		if (ret == -ENOMEM) {
			return ret;
		}
		k_msleep(TX_RETRY_DELAY_MS * (attempt + 1));
	}

	return ret;
}

int main(void)
{
	struct ieee802154_filter filter;
	enum ieee802154_hw_caps caps;
	bool tx_passed = false;
	int ret;

	printk("IEEE 802.15.4 sample\n");

	if (!device_is_ready(radio_dev)) {
		printk("[FAIL] radio not ready\n");
		return 0;
	}

	radio_api = (const struct ieee802154_radio_api *)radio_dev->api;

	caps = radio_api->get_capabilities(radio_dev);
	printk("caps=0x%x channel=%u pan=0x%04x\n", caps, RADIO_CHANNEL, PAN_ID);

	ret = radio_api->set_channel(radio_dev, RADIO_CHANNEL);
	if (ret < 0) {
		printk("[FAIL] set channel (%d)\n", ret);
		return 0;
	}

	filter.pan_id = PAN_ID;
	ret = radio_api->filter(radio_dev, true, IEEE802154_FILTER_TYPE_PAN_ID,
				&filter);
	if (ret < 0) {
		printk("[FAIL] PAN filter (%d)\n", ret);
		return 0;
	}

	filter.short_addr = SHORT_ADDR;
	ret = radio_api->filter(radio_dev, true,
				IEEE802154_FILTER_TYPE_SHORT_ADDR, &filter);
	if (ret < 0) {
		printk("[FAIL] short-addr filter (%d)\n", ret);
		return 0;
	}

	ret = radio_api->start(radio_dev);
	if (ret < 0 && ret != -EALREADY) {
		printk("[FAIL] start (%d)\n", ret);
		return 0;
	}

	if (caps & IEEE802154_HW_ENERGY_SCAN) {
		bool ed_ok;

		ret = radio_api->ed_scan(radio_dev, ED_SCAN_MS, ed_scan_done);
		if (ret < 0) {
			printk("[FAIL] ED scan start (%d)\n", ret);
			return 0;
		}
		if (k_sem_take(&ed_done, K_MSEC(500)) != 0) {
			printk("[FAIL] ED scan timeout\n");
			return 0;
		}
		ed_ok = ed_rssi != IEEE802154_MAC_RSSI_DBM_UNDEFINED;
		if (ed_ok) {
			printk("ED scan ch%u max RSSI=%d dBm\n", RADIO_CHANNEL, ed_rssi);
		} else {
			printk("[FAIL] ED scan returned undefined RSSI\n");
		}
		ret = resume_rx(RADIO_CHANNEL);
		if (ret < 0) {
			printk("[FAIL] resume RX (%d)\n", ret);
			return 0;
		}
		if (!ed_ok) {
			return 0;
		}
	}

	ret = transmit_probe();
	if (ret < 0) {
		printk("TX failed (%d); retrying\n", ret);
	} else {
		tx_passed = true;
		printk("[PASS] radio ch%u ED=%d TX ok\n", RADIO_CHANNEL, ed_rssi);
	}

	while (1) {
		k_sleep(K_SECONDS(2));
		ret = transmit_probe();
		if (ret < 0) {
			printk("TX retry failed (%d)\n", ret);
		} else if (!tx_passed) {
			tx_passed = true;
			printk("[PASS] radio ch%u ED=%d TX ok\n",
			       RADIO_CHANNEL, ed_rssi);
		} else {
			printk("[PASS] TX seq=%u\n", (uint8_t)(tx_seq - 1));
		}
		printk("rx_count=%u\n", rx_count);
	}

	return 0;
}

#endif
