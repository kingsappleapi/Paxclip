#!/usr/bin/env python3
"""Tests for the server's English-key localization runtime."""

from __future__ import annotations

import unittest

import clipman_server


class ServerLocalizationTests(unittest.TestCase):
    def tearDown(self) -> None:
        clipman_server.L.configure("en")

    def test_resolve_language(self) -> None:
        cases = {
            "zh_CN.UTF-8": "zh-CN",
            "zh-CN": "zh-CN",
            "zh_SG": "zh-CN",
            "zh": "zh-CN",
            "zh_TW.UTF-8": "en",
            "zh-Hant": "en",
            "zh_HK": "en",
            "en_US.UTF-8": "en",
            "C": "en",
            "POSIX": "en",
            "": "en",
        }
        for value, expected in cases.items():
            with self.subTest(value=value):
                self.assertEqual(clipman_server.L.resolve_language(value), expected)

    def test_configure_and_translate(self) -> None:
        self.assertEqual(clipman_server.L.configure("en"), "en")
        self.assertEqual(clipman_server.L.t("%dd ago"), "%dd ago")
        self.assertEqual(clipman_server.L.configure("zh-CN"), "zh-CN")
        self.assertEqual(clipman_server.L.t("%dd ago"), "%d 天前")
        self.assertEqual(clipman_server.L.format("%dd ago", 3), "3 天前")
        self.assertEqual(
            clipman_server.L.t("key missing from the catalog"),
            "key missing from the catalog",
        )

    def test_accept_language(self) -> None:
        self.assertEqual(clipman_server.L.resolve_accept_language("zh-CN,zh;q=0.9,en;q=0.8"), "zh-CN")
        self.assertEqual(clipman_server.L.resolve_accept_language("en-US,zh;q=0.5"), "en")
        self.assertEqual(clipman_server.L.resolve_accept_language("zh-TW,zh;q=0.9"), "en")
        self.assertEqual(clipman_server.L.resolve_accept_language("zh-CN;q=0,en;q=0.5"), "en")

    def test_setup_page_uses_accept_language(self) -> None:
        state = {"expires_unix_ms": 4102444800000, "remaining_downloads": 2}
        chinese = clipman_server.setup_page_html(
            "demo", state, "Mozilla/5.0 (Windows NT 10.0)", "zh-CN,zh;q=0.9"
        ).decode("utf-8")
        english = clipman_server.setup_page_html(
            "demo", state, "Mozilla/5.0 (Windows NT 10.0)", "en-US"
        ).decode("utf-8")
        self.assertIn('lang="zh-CN"', chinese)
        self.assertIn("在这台 Windows 计算机", chinese)
        self.assertIn('lang="en"', english)
        self.assertIn("On this Windows computer", english)


if __name__ == "__main__":
    unittest.main()
