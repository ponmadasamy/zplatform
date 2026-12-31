/*
 * Copyright (c) 2026 ZPlatform contributors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Raw IEEE 802.15.4 probe sender for the nRF52840-DK. The frame matches the
 * LP-CC2652RB receiver filter and payload used by the board radio bring-up.
 */

#include <zephyr/kernel.h>
#include <zephyr/device.h>
#include <zephyr/devicetree.h>
#include <zephyr/sys/printk.h>
#include <zephyr/net/net_pkt.h>
#include <zephyr/net/ieee802154_radio.h>

#define RADIO_CHANNEL 15
#define PAN_ID        0x2A2A
#define DEST_SHORT    0xC252
#define TX_INTERVAL   K_SECONDS(2)

#if !DT_HAS_CHOSEN(zephyr_ieee802154)
#error "nRF52840-DK must define zephyr,ieee802154"
#endif

static const struct device *const radio_dev =
	DEVICE_DT_GET(DT_CHOSEN(zephyr_ieee802154));
static const struct ieee802154_radio_api *radio_api;
static enum ieee802154_tx_mode tx_mode;
static uint8_t tx_seq;

int net_recv_data(struct net_if *iface, struct net_pkt *pkt)
{
	ARG_UNUSED(iface);
	net_pkt_unref(pkt);
	return 0;
}

enum net_verdict ieee802154_handle_ack(struct net_if *iface, struct net_pkt *pkt)
{
	ARG_UNUSED(iface);
	ARG_UNUSED(pkt);
	return NET_CONTINUE;
}

static int transmit_probe(void)
{
	/* Data frame, destination short address, no source address or ACK. */
	uint8_t frame[9] = {
		0x01, 0x08,
		0x00,
		PAN_ID & 0xff, PAN_ID >> 8,
		DEST_SHORT & 0xff, DEST_SHORT >> 8,
		'Z', 'P',
	};
	struct net_pkt *pkt;
	int ret;

	frame[2] = tx_seq++;
	pkt = net_pkt_alloc_with_buffer(NULL, sizeof(frame), NET_AF_UNSPEC, 0,
					K_MSEC(100));
	if (pkt == NULL) {
		return -ENOMEM;
	}

	if (net_pkt_write(pkt, frame, sizeof(frame)) < 0) {
		net_pkt_unref(pkt);
		return -EIO;
	}

	ret = radio_api->tx(radio_dev, tx_mode, pkt, pkt->buffer);
	net_pkt_unref(pkt);
	return ret;
}

int main(void)
{
	enum ieee802154_hw_caps caps;
	int ret;

	printk("IEEE 802.15.4 peer transmitter\n");
	printk("PAN=0x%04x channel=%u dst=0x%04x\n",
	       PAN_ID, RADIO_CHANNEL, DEST_SHORT);

	if (!device_is_ready(radio_dev)) {
		printk("[FAIL] radio not ready\n");
		return 0;
	}

	radio_api = (const struct ieee802154_radio_api *)radio_dev->api;
	caps = radio_api->get_capabilities(radio_dev);
	tx_mode = (caps & IEEE802154_HW_CSMA) != 0 ?
		IEEE802154_TX_MODE_CSMA_CA : IEEE802154_TX_MODE_CCA;
	printk("radio caps=0x%x tx_mode=%s\n", caps,
	       tx_mode == IEEE802154_TX_MODE_CSMA_CA ? "CSMA-CA" : "CCA");

	ret = radio_api->set_channel(radio_dev, RADIO_CHANNEL);
	if (ret < 0) {
		printk("[FAIL] set channel (%d)\n", ret);
		return 0;
	}

	ret = radio_api->start(radio_dev);
	if (ret < 0 && ret != -EALREADY) {
		printk("[FAIL] start radio (%d)\n", ret);
		return 0;
	}

	while (1) {
		ret = transmit_probe();
		if (ret == -EBUSY) {
			printk("[BUSY] CCA seq=%u; will retry next interval\n",
			       (uint8_t)(tx_seq - 1));
		} else if (ret < 0) {
			printk("[FAIL] TX seq=%u (%d)\n", (uint8_t)(tx_seq - 1), ret);
		} else {
			printk("[PASS] TX seq=%u\n", (uint8_t)(tx_seq - 1));
		}
		k_sleep(TX_INTERVAL);
	}

	return 0;
}
