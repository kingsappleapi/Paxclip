#!/usr/bin/env python3
"""Small Paxclip history server for Linux, Raspberry Pi, and VPS use."""

from __future__ import annotations

import argparse
import base64
import binascii
from datetime import datetime, timezone
import errno
from functools import lru_cache
import hashlib
import hmac
import html
import http.server
import ipaddress
import io
import json
import logging
from logging.handlers import RotatingFileHandler
import os
import re
import secrets
import shutil
import signal
import socket
import socketserver
import ssl
import subprocess
import sys
import tempfile
import time
import zlib
from pathlib import Path
from threading import BoundedSemaphore, Event, Lock, Thread
from typing import Any, Callable, Dict, List, Optional, Set, Tuple
from urllib.parse import parse_qs, urlparse
from urllib.parse import unquote


APP_VERSION = "2.7.2"
DEFAULT_CONFIG = "clipvault-server-settings.json"
BACKUP_PRUNE_INTERVAL_SECONDS = 60 * 60
TLS_HANDSHAKE_TIMEOUT_SECONDS = 15.0
CLIENT_SOCKET_TIMEOUT_SECONDS = 60.0
DATABASE_LOG_PATTERN = re.compile(r"(/api/v1/database/)[^\s\"?]+")
SETUP_LOG_PATTERN = re.compile(r"(/setup/)[A-Za-z0-9_-]+")
SETUP_PATH_PATTERN = re.compile(r"\A/setup/([A-Za-z0-9_-]{32,128})(?:/(connection\.clpconf))?\Z")
SETUP_STATE_FILE = "clipvault-server-setup-link.json"
SETUP_DEFAULT_MINUTES = 30
SETUP_DEFAULT_DOWNLOADS = 5
SETUP_MAX_MINUTES = 24 * 60
SETUP_MAX_DOWNLOADS = 50
METADATA_FILE = "clipvault-server-metadata.json"
METADATA_TOUCH_INTERVAL_MS = 5 * 60 * 1000
RELAY_TRANSFER_ID_PATTERN = re.compile(r"\A[0-9a-f]{32}\Z", re.ASCII)
RELAY_DEVICE_ID_PATTERN = re.compile(r"\Adid:clipman:cert:[0-9a-f]{32}\Z", re.ASCII)
RELAY_CERT_PIN_PATTERN = re.compile(r"\A[0-9a-f]{64}\Z", re.ASCII)
RELAY_CHUNK_INDEX_PATTERN = re.compile(r"\A(0|[1-9][0-9]{0,5})\Z", re.ASCII)
RELAY_RELAY_TRANSFER_MODES = ("auto_cache", "on_demand", "manual")
RELAY_ACK_STATUSES = ("completed", "declined", "cancelled")
RELAY_MAX_DEVICES_PER_ENVELOPE = 16
RELAY_MAX_DEVICES_PER_EVENT_WAIT = 25
RELAY_BASE64_PATTERN = re.compile(r"\A[A-Za-z0-9+/]*={0,2}\Z", re.ASCII)
RELAY_MIN_TTL_HOURS = 1
RELAY_MAX_TTL_HOURS = 168
RELAY_EVENTS_FILE = "relay-events.jsonl"
RELAY_INDEX_FILE = "relay-index.json"
RELAY_STATE_FILE = "relay-state.json"
RELAY_ENVELOPE_FILE = "relay-envelope.json"
RELAY_PAIRING_DIR = "relay-pairing"
RELAY_PAIRING_PATH_PATTERN = re.compile(r"\A/api/v2/relay/pairing/([A-Za-z0-9_-]{32,128})\Z", re.ASCII)
RELAY_TRANSFER_PATH_PATTERN = re.compile(r"\A/api/v2/relay/transfers/([0-9a-f]{32})\Z", re.ASCII)
RELAY_CHUNK_PATH_PATTERN = re.compile(
    r"\A/api/v2/relay/transfers/([0-9a-f]{32})/chunks/(0|[1-9][0-9]{0,5})/(0|[1-9][0-9]{0,5})\Z", re.ASCII
)
RELAY_TRANSFER_ACTION_PATTERN = re.compile(
    r"\A/api/v2/relay/transfers/([0-9a-f]{32})/(pull|ack)\Z", re.ASCII
)
SERVER_PORT_MIN = 20000
SERVER_PORT_MAX = 49151
BIND_ERROR_EXIT_CODE = 20
DATA_ROOT_LOCK_EXIT_CODE = 21
MAX_CA_CERTIFICATE_BYTES = 32 * 1024
PEM_CERTIFICATE_PATTERN = re.compile(
    rb"\A\s*(-----BEGIN CERTIFICATE-----\s+[A-Za-z0-9+/=\r\n]+-----END CERTIFICATE-----)\s*\Z"
)
DATABASE_ID_PATTERN = re.compile(r"\A[A-Za-z0-9_-]{32,128}\Z", re.ASCII)
WEB_ASSET_ROOT = Path(os.environ.get("CLIPMAN_WEB_ASSETS") or (Path(__file__).resolve().parent / "web"))
MAX_WEB_ASSET_BYTES = 16 * 1024 * 1024
MAX_WEB_BUNDLE_BYTES = 32 * 1024 * 1024
# Packaging fills this immutable fallback for older updaters that copy only the server.
WEB_BUNDLE = ""
WEB_ASSETS = {
    "index.html": "text/html; charset=utf-8", "app.js": "text/javascript",
    "localizations.js": "text/javascript", "localization.js": "text/javascript",
    "pagination.js": "text/javascript", "links.js": "text/javascript",
    "purify.min.js": "text/javascript", "rich.js": "text/javascript",
    "worker.js": "text/javascript", "style.css": "text/css",
    "client.wasm": "application/wasm", "wasm_exec.js": "text/javascript",
    "icon.png": "image/png",
}
WEB_CSP = ("default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; "
           "style-src 'self'; img-src 'self' data:; connect-src 'self'; worker-src 'self'; "
           "base-uri 'none'; form-action 'none'; frame-ancestors 'none'")

# --- BEGIN GENERATED LOCALIZATION CATALOG ---
LOCALIZATION_CATALOG: Dict[str, Dict[str, str]] = {
    "zh-CN": {
        "  %s  size=%d bytes  last_activity=%s": "  %s  大小=%d 字节  最后活动=%s",
        "%dd ago": "%d 天前",
        "%dh ago": "%d 小时前",
        "%dm ago": "%d 分钟前",
        "%ds ago": "%d 秒前",
        "%s  size=%d bytes  last_seen=%s  last_written=%s  backups=%d": "%s  大小=%d 字节  最后访问=%s  最后写入=%s  备份=%d",
        "--prune-databases-days must be greater than zero.": "--prune-databases-days 必须大于零。",
        "--share-minutes must be between 1 and 60.": "--share-minutes 必须在 1 到 60 之间。",
        "A private certificate authority can be exported only for an HTTPS server.": "只有 HTTPS 服务器才能导出私有证书颁发机构。",
        "A public temporary setup page requires HTTPS.": "公开的临时设置页面需要使用 HTTPS。",
        "A public temporary setup page requires HTTPS. Configure SetupBaseUrl with the public HTTPS address.": "公开的临时设置页面需要使用 HTTPS。请使用公开的 HTTPS 地址配置 SetupBaseUrl。",
        "A wildcard listening address cannot be used by Paxclip clients. Set AdvertiseHost to the DNS name or IP address clients use. On installed Linux servers, run: clipvaultserver host <listening-address> <client-address>": "Paxclip 客户端无法使用通配符监听地址。请将 AdvertiseHost 设置为客户端使用的 DNS 名称或 IP 地址。在已安装的 Linux 服务器上，请运行：clipvaultserver host <监听地址> <客户端地址>",
        "Add a DNS name to a generated HTTPS certificate. May be repeated.": "为生成的 HTTPS 证书添加 DNS 名称。可重复指定。",
        "Add an IP address to a generated HTTPS certificate. May be repeated.": "为生成的 HTTPS 证书添加 IP 地址。可重复指定。",
        "Additional hostnames, comma-separated (blank for none): ": "其他主机名，以逗号分隔（留空表示无）： ",
        "AdvertiseUrl cannot contain credentials, parameters, a query, or a fragment.": "AdvertiseUrl 不能包含凭据、参数、查询字符串或片段。",
        "AdvertiseUrl must be an HTTPS URL with a host name.": "AdvertiseUrl 必须是带主机名的 HTTPS URL。",
        "AdvertiseUrl must have a valid TCP port.": "AdvertiseUrl 必须包含有效的 TCP 端口。",
        "AdvertiseUrl must not contain a path.": "AdvertiseUrl 不能包含路径。",
        "Allow --delete-database to move a bucket touched in the last 24 hours. Use only after checking --list-databases-json.": "允许 --delete-database 移动最近 24 小时内访问过的存储桶。仅在检查 --list-databases-json 后使用。",
        "Allow non-local HTTP listeners without TLS. Use only behind a VPN, firewall, or reverse proxy.": "允许非本地 HTTP 监听器不使用 TLS。仅限在 VPN、防火墙或反向代理后面使用。",
        "Another Paxclip Server process is already using the data root %s. Stop that server before starting another one with the same data root.": "另一个 Paxclip 服务器进程正在使用数据根目录 %s。请先停止该服务器，再启动使用相同数据根目录的服务器。",
        "Authority SHA-256 fingerprint: %s": "证书颁发机构 SHA-256 指纹：%s",
        "Browser URL: %s/web/": "浏览器 URL：%s/web/",
        "Browser access disabled.": "浏览器访问已禁用。",
        "Browser access enabled: %s/web/": "浏览器访问已启用：%s/web/",
        "Browser access is disabled.": "浏览器访问已禁用。",
        "Browser access is unavailable: %s": "浏览器访问不可用：%s",
        "Browser access requires direct HTTPS or explicitly trusted HTTPS proxy IP addresses.": "浏览器访问需要直接使用 HTTPS，或使用明确受信任的 HTTPS 代理 IP 地址。",
        "Certificate URL: %s": "证书 URL：%s",
        "Certificate authority: %s": "证书颁发机构：%s",
        "Certificate creation cancelled.": "证书创建已取消。",
        "Certificate sharing stopped: %s.": "证书共享已停止：%s。",
        "Confirm a database maintenance action that moves buckets to DeletedDatabases.": "确认将存储桶移动到 DeletedDatabases 的数据库维护操作。",
        "Connect Paxclip to this server": "将 Paxclip 连接到此服务器",
        "Connection details written to %s": "连接详情已写入 %s",
        "Connection-file download limit for --create-setup-link (1 to %d; default %d).": "--create-setup-link 的连接文件下载次数上限（1 到 %d，默认 %d）。",
        "Connection-file downloads: %d": "连接文件下载次数：%d",
        "Could not create the HTTPS certificate: %s": "无法创建 HTTPS 证书：%s",
        "Could not create the temporary setup link: %s": "无法创建临时设置链接：%s",
        "Could not enable browser access: %s": "无法启用浏览器访问：%s",
        "Could not find an available Paxclip Server port.": "找不到可用的 Paxclip 服务器端口。",
        "Could not inspect the private certificate authority: %s": "无法检查私有证书颁发机构：%s",
        "Could not open a temporary certificate sharing port: %s": "无法打开临时证书共享端口：%s",
        "Could not save SetupBaseUrl: %s": "无法保存 SetupBaseUrl：%s",
        "Could not share the certificate authority: %s": "无法共享证书颁发机构：%s",
        "Could not write the Paxclip Server connection files: %s": "无法写入 Paxclip 服务器连接文件：%s",
        "Create a temporary browser setup link and exit.": "创建临时浏览器设置链接并退出。",
        "Create or renew a private-CA HTTPS certificate, update settings, and exit.": "创建或续期私有 CA 的 HTTPS 证书，更新设置并退出。",
        "Database bucket not found: %s": "未找到数据库存储桶：%s",
        "Database buckets older than %d days that would be moved:": "将被移动的、超过 %d 天未活动的数据库存储桶：",
        "Database buckets:": "数据库存储桶：",
        "Delete the downloaded connection file when setup is complete.": "设置完成后，请删除下载的连接文件。",
        "Detected non-loopback IP addresses:": "检测到的非回环 IP 地址：",
        "Disable the browser client, save settings and exit; restart the server afterwards.": "禁用浏览器客户端，保存设置并退出；之后重启服务器。",
        "Download Paxclip server connection": "下载 Paxclip 服务器连接",
        "Download the connection file on the device where you want to configure Paxclip.": "请在要配置 Paxclip 的设备上下载连接文件。",
        "Each --web-proxy-address must be an explicit IP address.": "每个 --web-proxy-address 都必须是明确的 IP 地址。",
        "Enable the HTTPS browser client, save settings and exit; restart the server afterwards.": "启用 HTTPS 浏览器客户端，保存设置并退出；之后重启服务器。",
        "Enter your history password. The server never receives or stores it.": "输入你的历史记录密码。服务器永远不会接收或存储该密码。",
        "Expires: %s": "过期时间：%s",
        "Explicit IP of a trusted HTTPS reverse proxy; may be repeated. Proxy must replace Host and X-Forwarded-Proto.": "受信任的 HTTPS 反向代理的明确 IP；可重复指定。代理必须替换 Host 和 X-Forwarded-Proto。",
        "Finish setup in Paxclip": "在 Paxclip 中完成设置",
        "Get Paxclip": "获取 Paxclip",
        "HTTPS certificate file": "HTTPS 证书文件",
        "Import the refreshed .clpconf file in current Paxclip clients, then restart Paxclip Server.": "请在当前 Paxclip 客户端中导入更新后的 .clpconf 文件，然后重启 Paxclip 服务器。",
        "Importable connection file written to %s": "可导入的连接文件已写入 %s",
        "Include all detected addresses in the certificate? [Y/n] ": "是否将所有检测到的地址包含在证书中？[Y/n] ",
        "Invalid AdvertiseUrl: %s": "无效的 AdvertiseUrl：%s",
        "Invalid certificate DNS name: %s": "无效的证书 DNS 名称：%s",
        "Invalid certificate IP address: %s": "无效的证书 IP 地址：%s",
        "It contains the server token. It does not contain your clipboard history password.": "它包含服务器令牌，但不包含你的剪贴板历史记录密码。",
        "Keep the downloaded file private.": "请妥善保管下载的文件，不要泄露。",
        "Keep this file private. After every Paxclip client has been configured,": "请妥善保管此文件。所有 Paxclip 客户端配置完成后，",
        "Lifetime for --create-setup-link (1 to %d; default %d).": "--create-setup-link 的有效时长（1 到 %d，默认 %d）。",
        "List database buckets as JSON and exit.": "以 JSON 格式列出数据库存储桶并退出。",
        "List database buckets known to this server and exit.": "列出此服务器已知的数据库存储桶并退出。",
        "List database buckets whose last activity is older than this many days. Add --confirm to move them to DeletedDatabases.": "列出最后活动时间早于指定天数的数据库存储桶。添加 --confirm 可将它们移动到 DeletedDatabases。",
        "Minutes to share the public authority with --share-ca (1 to 60; default 10).": "通过 --share-ca 共享公共证书颁发机构的分钟数（1 到 60，默认 10）。",
        "Move one database bucket to DeletedDatabases. Requires --confirm and refuses buckets touched in the last 24 hours unless --force-recent is also passed.": "将一个数据库存储桶移动到 DeletedDatabases。需要 --confirm，且除非同时传入 --force-recent，否则拒绝移动最近 24 小时内访问过的存储桶。",
        "Moved %s to %s": "已将 %s 移动到 %s",
        "Moved database bucket to %s": "已将数据库存储桶移动到 %s",
        "No Paxclip Server database buckets found.": "未找到 Paxclip 服务器数据库存储桶。",
        "No database buckets older than %d days.": "没有超过 %d 天的数据库存储桶。",
        "No non-loopback IP addresses were detected. Localhost remains included automatically.": "未检测到非回环 IP 地址。localhost 仍会自动包含在内。",
        "No private certificate authority is configured.": "未配置私有证书颁发机构。",
        "No temporary setup link is active.": "当前没有生效的临时设置链接。",
        "No usable DNS name or IP address was available for the server certificate.": "没有可用于服务器证书的 DNS 名称或 IP 地址。",
        "Nothing was changed. Add --confirm to move these buckets to DeletedDatabases.": "未做任何更改。添加 --confirm 可将这些存储桶移动到 DeletedDatabases。",
        "Older clients may still require the public authority to be installed in the operating system trust store.": "较旧的客户端可能仍需要将公共证书颁发机构安装到操作系统的信任存储中。",
        "On this Android device, download the connection file and open it with Paxclip.": "在这台 Android 设备上下载连接文件，然后用 Paxclip 打开。",
        "On this Linux computer, download the connection file, then import it from Paxclip Settings.": "在这台 Linux 计算机上下载连接文件，然后在 Paxclip 设置中导入。",
        "On this Mac, download the connection file, then import it from Paxclip Settings.": "在这台 Mac 上下载连接文件，然后在 Paxclip 设置中导入。",
        "On this Windows computer, download the connection file, then import it from Paxclip Preferences.": "在这台 Windows 计算机上下载连接文件，然后在 Paxclip 首选项中导入。",
        "On this iPhone or iPad, download the connection file and choose Paxclip when iOS asks how to open it.": "在这台 iPhone 或 iPad 上下载连接文件，并在 iOS 询问打开方式时选择 Paxclip。",
        "Open the downloaded <code>.clpconf</code> file with Paxclip, or use <strong>Import server connection file</strong> in Paxclip Settings or Preferences.": "用 Paxclip 打开下载的 <code>.clpconf</code> 文件，或在 Paxclip 设置/首选项中使用<strong>导入服务器连接文件</strong>。",
        "OpenSSL failed: %s": "OpenSSL 执行失败：%s",
        "OpenSSL returned an unrecognized certificate date: %s": "OpenSSL 返回了无法识别的证书日期：%s",
        "OpenSSL was not found. Install OpenSSL (Git for Windows includes it), then try again.": "未找到 OpenSSL。请安装 OpenSSL（Git for Windows 自带），然后重试。",
        "Override database path and save it.": "覆盖数据库路径并保存。",
        "Override listen host for this run and save it.": "覆盖本次运行的监听主机并保存。",
        "Override listen port for this run and save it.": "覆盖本次运行的监听端口并保存。",
        "Override log path and save it.": "覆盖日志路径并保存。",
        "Override the host written to connection details for this run and save it.": "覆盖本次运行写入连接详情的主机并保存。",
        "Override the listen host used by --share-ca.": "覆盖 --share-ca 使用的监听主机。",
        "Path to server settings JSON.": "服务器设置 JSON 文件路径。",
        "Paxclip Server %s listening on %s": "Paxclip 服务器 %s 正在监听 %s",
        "Paxclip Server HTTPS certificate was not found: %s": "未找到 Paxclip 服务器 HTTPS 证书：%s",
        "Paxclip Server HTTPS private key was not found: %s": "未找到 Paxclip 服务器 HTTPS 私钥：%s",
        "Paxclip Server HTTPS requires both CertFile and KeyFile. No listener was started.": "Paxclip 服务器 HTTPS 需要同时提供 CertFile 和 KeyFile。未启动监听器。",
        "Paxclip Server connection details": "Paxclip 服务器连接详情",
        "Paxclip Server could not acquire an exclusive lock for data root %s: %s": "Paxclip 服务器无法获取数据根目录 %s 的独占锁：%s",
        "Paxclip Server could not load its HTTPS certificate and key: %s": "Paxclip 服务器无法加载其 HTTPS 证书和密钥：%s",
        "Paxclip Server could not open its data-root lock at %s: %s": "Paxclip 服务器无法打开位于 %s 的数据根目录锁：%s",
        "Paxclip Server stopping.": "Paxclip 服务器正在停止。",
        "Paxclip for iPhone and iPad on the App Store": "在 App Store 获取 Paxclip iPhone 和 iPad 版",
        "Please answer yes or no.": "请回答 yes 或 no。",
        "Port: %s": "端口：%s",
        "Print an available persistent server port and exit.": "输出一个可用的持久服务器端口并退出。",
        "Print detected non-loopback IP addresses suitable for a generated HTTPS certificate and exit.": "输出检测到的可用于生成 HTTPS 证书的非回环 IP 地址并退出。",
        "Print the Paxclip Server version and exit.": "输出 Paxclip 服务器版本并退出。",
        "Print the bearer token and exit.": "输出持有者令牌并退出。",
        "Print the configured private authority SHA-256 fingerprint and exit.": "输出已配置私有证书颁发机构的 SHA-256 指纹并退出。",
        "Print the enabled HTTPS browser URL and exit; never prints credentials.": "输出已启用的 HTTPS 浏览器 URL 并退出；绝不会输出凭据。",
        "Private CA SHA-256 fingerprint: %s": "私有 CA SHA-256 指纹：%s",
        "Private CA expires: %s": "私有 CA 过期时间：%s",
        "Private CA host: %s": "私有 CA 主机：%s",
        "Private CA subject: %s": "私有 CA 主题：%s",
        "Public HTTP or HTTPS root used when creating a setup link; public addresses require HTTPS. Saves SetupBaseUrl.": "创建设置链接时使用的公共 HTTP 或 HTTPS 根地址；公共地址需要 HTTPS。保存到 SetupBaseUrl。",
        "Public HTTPS root written to connection files behind a reverse proxy; may include a nonstandard port. Saves AdvertiseUrl.": "反向代理后写入连接文件的公共 HTTPS 根地址；可包含非标准端口。保存到 AdvertiseUrl。",
        "Python cannot inspect the configured HTTPS certificate on this system.": "此系统上的 Python 无法检查已配置的 HTTPS 证书。",
        "Refusing to move a database bucket without --confirm. This is intentionally not automatic.": "拒绝在没有 --confirm 的情况下移动数据库存储桶。此操作有意不自动执行。",
        "Refusing to move recently active database bucket %s. Last activity was %s. Wait 24 hours or add --force-recent if you are certain this is the right bucket.": "拒绝移动最近活跃的数据库存储桶 %s。最后活动时间为 %s。请等待 24 小时，或确认无误后添加 --force-recent。",
        "Refusing to start an insecure remote Paxclip Server listener.\nUse --cert-file and --key-file for direct HTTPS, run behind a TLS reverse proxy, bind to localhost/private VPN address, or pass --allow-insecure-remote only for deliberate private-network testing.": "拒绝启动不安全的远程 Paxclip 服务器监听器。\n请使用 --cert-file 和 --key-file 直接启用 HTTPS，在 TLS 反向代理后运行，绑定到 localhost/专用 VPN 地址，或仅在有意进行专用网络测试时传入 --allow-insecure-remote。",
        "Replace the private certificate authority when generating HTTPS. Existing clients must trust the new authority.": "生成 HTTPS 时替换私有证书颁发机构。现有客户端必须信任新的证书颁发机构。",
        "Restart Paxclip Server to apply this setting. History and tokens are unchanged.": "重启 Paxclip 服务器以应用此设置。历史记录和令牌保持不变。",
        "Review the server address.": "核对服务器地址。",
        "Revoke early with --revoke-setup-link.": "可使用 --revoke-setup-link 提前撤销。",
        "Revoke the current temporary browser setup link and exit.": "撤销当前的临时浏览器设置链接并退出。",
        "Run a Paxclip history server.": "运行 Paxclip 历史记录服务器。",
        "SHA-256 fingerprint: %s": "SHA-256 指纹：%s",
        "Save the settings and confirm that history loads.": "保存设置并确认历史记录可以加载。",
        "Server address: %s": "服务器地址：%s",
        "Server certificate expires: %s": "服务器证书过期时间：%s",
        "Server certificate: %s": "服务器证书：%s",
        "Set AdvertiseHost to the DNS name or IP address clients use before exporting a private authority.": "导出私有证书颁发机构前，请将 AdvertiseHost 设置为客户端使用的 DNS 名称或 IP 地址。",
        "Set AdvertiseHost, or pass --share-host with an address the client can reach.": "请设置 AdvertiseHost，或传入客户端可访问的地址作为 --share-host。",
        "Setup URL: %s": "设置 URL：%s",
        "Setup link downloads must be between 1 and %d.": "设置链接的下载次数必须在 1 到 %d 之间。",
        "Setup link minutes must be between 1 and %d.": "设置链接的有效分钟数必须在 1 到 %d 之间。",
        "SetupBaseUrl cannot contain credentials, a query, or a fragment.": "SetupBaseUrl 不能包含凭据、查询字符串或片段。",
        "SetupBaseUrl must be an HTTP or HTTPS URL with a host name.": "SetupBaseUrl 必须是带主机名的 HTTP 或 HTTPS URL。",
        "SetupBaseUrl must not contain a path.": "SetupBaseUrl 不能包含路径。",
        "Sharing stops after the first download or %d minute%s.": "首次下载后或 %d 分钟%s后停止共享。",
        "TLS certificate PEM file for direct HTTPS and save it.": "用于直接 HTTPS 的 TLS 证书 PEM 文件并保存。",
        "TLS private key PEM file for direct HTTPS and save it.": "用于直接 HTTPS 的 TLS 私钥 PEM 文件并保存。",
        "Temporarily share only the public certificate authority over HTTP and exit after one download or the time limit.": "仅通过 HTTP 临时共享公共证书颁发机构，并在一次下载或到达时间限制后退出。",
        "Temporary setup link revoked.": "临时设置链接已撤销。",
        "The %s does not contain a PEM certificate.": "%s 不包含 PEM 证书。",
        "The %s exceeds the %d-byte limit.": "%s 超过 %d 字节限制。",
        "The %s must contain exactly one PEM CERTIFICATE block.": "%s 必须恰好包含一个 PEM CERTIFICATE 块。",
        "The %s must not contain private key material.": "%s 不能包含私钥内容。",
        "The certificate authority was not found. Create the HTTPS certificate first.": "未找到证书颁发机构。请先创建 HTTPS 证书。",
        "The configured HTTPS certificate could not be inspected.": "无法检查已配置的 HTTPS 证书。",
        "The configured HTTPS certificate file was not found.": "未找到已配置的 HTTPS 证书文件。",
        "The configured HTTPS certificate is not valid for advertised host %s.": "已配置的 HTTPS 证书对通告主机 %s 无效。",
        "The configured authority certificate cannot sign certificates.": "已配置的证书颁发机构证书不能签发证书。",
        "The configured authority certificate does not expose valid dates.": "已配置的证书颁发机构证书未提供有效日期。",
        "The configured authority certificate has expired.": "已配置的证书颁发机构证书已过期。",
        "The configured authority certificate is not marked as a certificate authority.": "已配置的证书颁发机构证书未标记为证书颁发机构。",
        "The configured authority certificate is not valid yet.": "已配置的证书颁发机构证书尚未生效。",
        "The configured authority file is not a public PEM certificate.": "已配置的证书颁发机构文件不是公共 PEM 证书。",
        "The configured private certificate authority file was not found.": "未找到已配置的私有证书颁发机构文件。",
        "The generated server certificate failed its usage checks.": "生成的服务器证书未通过用途检查。",
        "The listening port must be between 1 and 65535.": "监听端口必须在 1 到 65535 之间。",
        "This page does not inspect your device, load external resources or send analytics. Its platform suggestion uses only the browser identification sent with this request.": "此页面不会检查你的设备、加载外部资源或发送分析数据。其平台建议仅使用本次请求附带的浏览器标识。",
        "This temporary page expires at %s or after %d more connection-file downloads.": "此临时页面将于 %s 过期，或在再下载 %d 次连接文件后失效。",
        "Token: %s": "令牌：%s",
        "Use --list-databases-json for full IDs and exact timestamps.": "使用 --list-databases-json 可查看完整 ID 和精确时间戳。",
        "Use --show-token to print the bearer token for client setup.": "使用 --show-token 可输出用于客户端设置的持有者令牌。",
        "WebProxyAddresses must be a list of explicit proxy IP addresses.": "WebProxyAddresses 必须是明确的代理 IP 地址列表。",
        "Windows, macOS, Linux and Android downloads": "Windows、macOS、Linux 和 Android 下载",
        "Write importable and plain text server connection files beside the settings file.": "在设置文件旁写入可导入的和纯文本的服务器连接文件。",
        "delete this file or move the details to your password manager.": "删除此文件，或将详情移入密码管理器。",
        "download completed": "下载已完成",
        "private certificate authority": "私有证书颁发机构",
        "time limit reached": "已到时间限制",
        "unknown": "未知",
        "unknown error": "未知错误"
    }
}
# --- END GENERATED LOCALIZATION CATALOG ---


class Localization:
    """English sentence lookup with a bundled Simplified Chinese catalog."""

    _language = "en"

    @staticmethod
    def resolve_language(locale: Optional[str]) -> str:
        if not locale:
            return "en"
        normalized = str(locale).strip().lower().replace("_", "-")
        normalized = re.split(r"[.@]", normalized, maxsplit=1)[0]
        if normalized in {"", "c", "posix"}:
            return "en"
        if normalized.startswith("zh"):
            parts = normalized.split("-")[1:]
            if "hant" in normalized or any(part in {"tw", "hk", "mo"} for part in parts):
                return "en"
            return "zh-CN"
        return "en"

    @classmethod
    def configure(cls, locale: Optional[str] = None) -> str:
        if locale is None:
            locale = os.environ.get("CLIPMAN_LANG", "")
            if not locale:
                for name in ("LC_ALL", "LC_MESSAGES", "LANG"):
                    locale = os.environ.get(name, "")
                    if locale:
                        break
        cls._language = cls.resolve_language(locale)
        return cls._language

    @classmethod
    def language(cls) -> str:
        return cls._language

    @classmethod
    def t(cls, text: str, language: Optional[str] = None) -> str:
        lang = cls._language if language is None else language
        translations = LOCALIZATION_CATALOG.get(lang)
        if translations and text in translations and translations[text]:
            return translations[text]
        return text

    @classmethod
    def format(cls, template: str, *args: Any, language: Optional[str] = None) -> str:
        translated = cls.t(template, language)
        return translated % args if args else translated

    @classmethod
    def resolve_accept_language(cls, header: str) -> str:
        for part in str(header or "").split(","):
            pieces = [piece.strip() for piece in part.split(";")]
            token = pieces[0].lower()
            if not token:
                continue
            if any(piece.replace(" ", "").lower() == "q=0" or piece.replace(" ", "").lower().startswith("q=0.0") for piece in pieces[1:]):
                continue
            if token.startswith("zh"):
                return cls.resolve_language(token)
            if token.split("-", 1)[0] == "en":
                return "en"
        return "en"


L = Localization
Localization.configure()


def now_ms() -> int:
    return int(time.time() * 1000)


def random_high_port() -> int:
    return 49152 + secrets.randbelow(65535 - 49152)


def find_available_server_port(attempts: int = 256) -> int:
    """Choose a persistent listener port outside Windows' dynamic range."""
    for _ in range(attempts):
        port = SERVER_PORT_MIN + secrets.randbelow(SERVER_PORT_MAX - SERVER_PORT_MIN + 1)
        probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            probe.bind(("127.0.0.1", port))
            return port
        except OSError:
            pass
        finally:
            probe.close()
    raise RuntimeError(L.t("Could not find an available Paxclip Server port."))


def random_token() -> str:
    return base64.urlsafe_b64encode(secrets.token_bytes(32)).decode("ascii").rstrip("=")


def make_private_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path, 0o700)
    except OSError:
        pass


def make_private_file(path: Path) -> None:
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass


def file_owner(path: Path) -> Tuple[int, int] | None:
    try:
        value = path.stat()
        return value.st_uid, value.st_gid
    except (AttributeError, OSError):
        return None


def restore_file_owner(path: Path, owner: Tuple[int, int] | None) -> None:
    if owner is None or not hasattr(os, "chown"):
        return
    try:
        os.chown(path, owner[0], owner[1])
    except OSError:
        pass


def revision(path: Path) -> str:
    if not path.exists():
        return ""
    stat = path.stat()
    token = f"{stat.st_size:x}-{stat.st_mtime_ns:x}".encode("ascii")
    return base64.urlsafe_b64encode(token).decode("ascii").rstrip("=")


def modified_ms(path: Path) -> int:
    return int(path.stat().st_mtime * 1000) if path.exists() else 0


def load_settings(config_path: Path) -> Tuple[Dict[str, Any], bool]:
    created = not config_path.exists()
    if config_path.exists():
        with config_path.open("r", encoding="utf-8-sig") as f:
            settings = json.load(f)
    else:
        settings = {}

    data_dir = default_data_dir()
    settings.setdefault("Host", "127.0.0.1")
    settings.setdefault("AdvertiseHost", "")
    settings.setdefault("AdvertiseUrl", "")
    if "Port" not in settings:
        settings["Port"] = find_available_server_port()
    settings.setdefault("DatabasePath", str(data_dir / "clipvault-history.clipdb"))
    settings.setdefault("AuthToken", random_token())
    settings.setdefault("LogPath", str(default_log_path()))
    settings.setdefault("CertFile", "")
    settings.setdefault("KeyFile", "")
    settings.setdefault("CaFile", "")
    settings.setdefault("AllowInsecureRemote", False)
    settings.setdefault("SetupBaseUrl", "")
    settings.setdefault("WebClientEnabled", False)
    settings.setdefault("WebProxyAddresses", [])
    settings.setdefault("BackupIntervalMinutes", 60)
    settings.setdefault("BackupRetentionHours", 24)
    settings.setdefault("MaxBackups", 48)
    settings.setdefault("CreateBackupBeforeEveryUpload", True)
    settings.setdefault("DatabasePruneDays", 0)
    settings.setdefault("DatabasePruneIntervalHours", 24)
    settings.setdefault("MaxDatabaseBytes", 64 * 1024 * 1024)
    settings.setdefault("RelayEnabled", False)
    settings.setdefault("RelayMaxTotalBytes", 2 * 1024 * 1024 * 1024)
    settings.setdefault("RelayDefaultTtlHours", 24)
    settings.setdefault("RelayMaxChunkBytes", 4 * 1024 * 1024)
    settings.setdefault("RelayMaxEnvelopeBytes", 64 * 1024)
    settings.setdefault("RelayEventsWaitMaxSeconds", 25)
    settings.setdefault("RelaySweepIntervalSeconds", 300)
    if created:
        save_settings(config_path, settings)
    return settings, created


def default_data_dir() -> Path:
    if os.name == "nt":
        root = os.environ.get("LOCALAPPDATA") or os.environ.get("APPDATA")
        if root:
            return Path(root).expanduser() / "Paxclip Server"
        return Path.home() / "AppData" / "Local" / "Paxclip Server"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "Paxclip Server"
    root = os.environ.get("XDG_DATA_HOME", "")
    if root:
        return Path(root).expanduser() / "clipvault-server"
    return Path.home() / ".local" / "share" / "clipvault-server"


def default_state_dir() -> Path:
    if os.name == "nt":
        return default_data_dir()
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Logs" / "Paxclip Server"
    root = os.environ.get("XDG_STATE_HOME", "")
    if root:
        return Path(root).expanduser() / "clipvault-server"
    return Path.home() / ".local" / "state" / "clipvault-server"


def default_log_path() -> Path:
    return default_state_dir() / "logs" / "clipvault-server.log"


def has_tls(settings: Dict[str, Any]) -> bool:
    return bool(str(settings.get("CertFile", "")).strip() and str(settings.get("KeyFile", "")).strip())


def create_tls_context(settings: Dict[str, Any]) -> ssl.SSLContext | None:
    certificate = str(settings.get("CertFile", "")).strip()
    key = str(settings.get("KeyFile", "")).strip()
    if bool(certificate) != bool(key):
        raise SystemExit(L.t("Paxclip Server HTTPS requires both CertFile and KeyFile. No listener was started."))
    if not certificate:
        return None
    certificate_path = Path(certificate).expanduser()
    key_path = Path(key).expanduser()
    if not certificate_path.is_file():
        raise SystemExit(L.format("Paxclip Server HTTPS certificate was not found: %s", certificate_path))
    if not key_path.is_file():
        raise SystemExit(L.format("Paxclip Server HTTPS private key was not found: %s", key_path))
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    try:
        context.load_cert_chain(str(certificate_path), str(key_path))
    except (OSError, ssl.SSLError) as error:
        raise SystemExit(L.format("Paxclip Server could not load its HTTPS certificate and key: %s", error))
    return context


def listen_scheme(settings: Dict[str, Any]) -> str:
    return "https" if has_tls(settings) else "http"


def listen_prefix(settings: Dict[str, Any]) -> str:
    return f"{listen_scheme(settings)}://{settings['Host']}:{settings['Port']}/"


def advertised_host(settings: Dict[str, Any]) -> str:
    value = str(settings.get("AdvertiseHost", "")).strip()
    host = value or str(settings["Host"]).strip()
    if host.strip("[]") in {"0.0.0.0", "::"}:
        raise RuntimeError(L.t(
            "A wildcard listening address cannot be used by Paxclip clients. "
            "Set AdvertiseHost to the DNS name or IP address clients use. On installed Linux servers, "
            "run: clipvaultserver host <listening-address> <client-address>"
        ))
    return host


def validate_advertise_url(value: str) -> str:
    value = value.strip()
    parsed = urlparse(value)
    if any(character.isspace() for character in value) or parsed.scheme != "https" or not parsed.hostname:
        raise ValueError(L.t("AdvertiseUrl must be an HTTPS URL with a host name."))
    if parsed.username or parsed.password or parsed.params or parsed.query or parsed.fragment:
        raise ValueError(L.t("AdvertiseUrl cannot contain credentials, parameters, a query, or a fragment."))
    if parsed.path not in {"", "/"}:
        raise ValueError(L.t("AdvertiseUrl must not contain a path."))
    try:
        port = parsed.port
    except ValueError as error:
        raise ValueError(L.t("AdvertiseUrl must have a valid TCP port.")) from error
    if parsed.netloc.endswith(":") or (port is not None and not 1 <= port <= 65535):
        raise ValueError(L.t("AdvertiseUrl must have a valid TCP port."))
    return f"https://{parsed.netloc}"


def is_local_or_private_host(host: str) -> bool:
    host = (host or "").strip().lower()
    if host in {"localhost", "localhost.localdomain"}:
        return True
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        return False
    if address.is_unspecified:
        return False
    if address.is_loopback or address.is_link_local or address.is_private:
        return True
    if isinstance(address, ipaddress.IPv4Address) and address in ipaddress.ip_network("100.64.0.0/10"):
        return True
    return False


def is_local_or_private_setup_host(host: str) -> bool:
    if is_local_or_private_host(host):
        return True
    try:
        addresses = {
            item[4][0].split("%", 1)[0]
            for item in socket.getaddrinfo(host, None, type=socket.SOCK_STREAM)
        }
    except (OSError, socket.gaierror):
        return False
    return bool(addresses) and all(is_local_or_private_host(address) for address in addresses)


def setup_state_path(config_path: Path) -> Path:
    return config_path.parent / SETUP_STATE_FILE


def setup_base_url(settings: Dict[str, Any], override: str = "") -> str:
    configured = (override or str(settings.get("SetupBaseUrl", "")) or str(settings.get("AdvertiseUrl", ""))).strip()
    if configured:
        parsed = urlparse(configured)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname:
            raise ValueError(L.t("SetupBaseUrl must be an HTTP or HTTPS URL with a host name."))
        if parsed.username or parsed.password or parsed.query or parsed.fragment:
            raise ValueError(L.t("SetupBaseUrl cannot contain credentials, a query, or a fragment."))
        if parsed.path not in {"", "/"}:
            raise ValueError(L.t("SetupBaseUrl must not contain a path."))
        if parsed.scheme == "http" and not is_local_or_private_setup_host(parsed.hostname):
            raise ValueError(L.t("A public temporary setup page requires HTTPS."))
        return configured.rstrip("/")

    host = advertised_host(settings)
    if not has_tls(settings) and not is_local_or_private_setup_host(host.strip("[]")):
        raise ValueError(
            L.t("A public temporary setup page requires HTTPS. Configure SetupBaseUrl with the public HTTPS address.")
        )
    host_for_url = f"[{host}]" if ":" in host and not host.startswith("[") else host
    return f"{listen_scheme(settings)}://{host_for_url}:{int(settings['Port'])}"


def create_setup_link(
    config_path: Path,
    settings: Dict[str, Any],
    minutes: int = SETUP_DEFAULT_MINUTES,
    downloads: int = SETUP_DEFAULT_DOWNLOADS,
    base_url_override: str = "",
) -> Tuple[str, Dict[str, Any]]:
    if not 1 <= minutes <= SETUP_MAX_MINUTES:
        raise ValueError(L.format("Setup link minutes must be between 1 and %d.", SETUP_MAX_MINUTES))
    if not 1 <= downloads <= SETUP_MAX_DOWNLOADS:
        raise ValueError(L.format("Setup link downloads must be between 1 and %d.", SETUP_MAX_DOWNLOADS))
    base_url = setup_base_url(settings, base_url_override)
    code = random_token()
    state = {
        "version": 1,
        "code_sha256": hashlib.sha256(code.encode("ascii")).hexdigest(),
        "created_unix_ms": now_ms(),
        "expires_unix_ms": now_ms() + minutes * 60 * 1000,
        "remaining_downloads": downloads,
    }
    target = setup_state_path(config_path)
    owner = file_owner(config_path)
    make_private_dir(target.parent)
    tmp = target.with_suffix(target.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as stream:
        json.dump(state, stream, indent=2, sort_keys=True)
        stream.write("\n")
    make_private_file(tmp)
    tmp.replace(target)
    restore_file_owner(target, owner)
    make_private_file(target)
    return f"{base_url}/setup/{code}", state


def revoke_setup_link(config_path: Path) -> bool:
    target = setup_state_path(config_path)
    try:
        target.unlink()
        return True
    except FileNotFoundError:
        return False


def load_valid_setup_state(config_path: Path, code: str) -> Dict[str, Any] | None:
    target = setup_state_path(config_path)
    try:
        value = json.loads(target.read_text(encoding="utf-8-sig"))
        expected = str(value["code_sha256"])
        actual = hashlib.sha256(code.encode("ascii")).hexdigest()
        if not hmac.compare_digest(expected, actual):
            return None
        if int(value["expires_unix_ms"]) <= now_ms() or int(value["remaining_downloads"]) <= 0:
            revoke_setup_link(config_path)
            return None
        return value
    except (FileNotFoundError, KeyError, TypeError, ValueError, json.JSONDecodeError, OSError):
        return None


def consume_setup_download(config_path: Path, code: str) -> Dict[str, Any] | None:
    state = load_valid_setup_state(config_path, code)
    if state is None:
        return None
    remaining = int(state["remaining_downloads"]) - 1
    if remaining <= 0:
        revoke_setup_link(config_path)
    else:
        state["remaining_downloads"] = remaining
        target = setup_state_path(config_path)
        owner = file_owner(target)
        tmp = target.with_suffix(target.suffix + ".tmp")
        with tmp.open("w", encoding="utf-8") as stream:
            json.dump(state, stream, indent=2, sort_keys=True)
            stream.write("\n")
        make_private_file(tmp)
        tmp.replace(target)
        restore_file_owner(target, owner)
        make_private_file(target)
    return state


def validate_network_security(settings: Dict[str, Any]) -> None:
    host = str(settings.get("Host", "")).strip()
    if has_tls(settings):
        return
    if is_local_or_private_host(host):
        return
    if bool(settings.get("AllowInsecureRemote", False)):
        logging.warning("Insecure remote HTTP listener allowed by configuration. Use only behind a VPN, firewall, or reverse proxy.")
        return
    raise SystemExit(L.t(
        "Refusing to start an insecure remote Paxclip Server listener.\n"
        "Use --cert-file and --key-file for direct HTTPS, run behind a TLS reverse proxy, "
        "bind to localhost/private VPN address, or pass --allow-insecure-remote only for deliberate private-network testing."
    ))


def configure_logging(settings: Dict[str, Any]) -> None:
    log_path = Path(str(settings.get("LogPath", default_log_path()))).expanduser()
    make_private_dir(log_path.parent)
    root = logging.getLogger()
    root.handlers.clear()
    root.setLevel(logging.INFO)
    formatter = logging.Formatter("%(asctime)s %(levelname)s %(message)s")
    file_handler = RotatingFileHandler(log_path, maxBytes=1024 * 1024, backupCount=5, encoding="utf-8")
    file_handler.setFormatter(formatter)
    root.addHandler(file_handler)
    stream_handler = logging.StreamHandler()
    stream_handler.setFormatter(formatter)
    root.addHandler(stream_handler)
    make_private_file(log_path)


def save_settings(config_path: Path, settings: Dict[str, Any]) -> None:
    owner = file_owner(config_path)
    make_private_dir(config_path.parent)
    tmp = config_path.with_suffix(config_path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(settings, f, indent=2, sort_keys=True)
    make_private_file(tmp)
    tmp.replace(config_path)
    restore_file_owner(config_path, owner)
    make_private_file(config_path)


class DataRootLockError(RuntimeError):
    pass


def resolved_data_root(settings: Dict[str, Any]) -> Path:
    return Path(str(settings["DatabasePath"])).resolve(strict=False).parent


class DataRootLock:
    """Hold an OS-enforced exclusive lock for one server data root."""

    def __init__(self, root: Path):
        self.root = root.expanduser().resolve(strict=False)
        self.path = self.root / ".clipvault-server.lock"
        self._handle: Any | None = None

    def acquire(self) -> None:
        if self._handle is not None:
            return
        try:
            make_private_dir(self.root)
            flags = os.O_RDWR | os.O_CREAT
            if hasattr(os, "O_BINARY"):
                flags |= os.O_BINARY
            if hasattr(os, "O_NOFOLLOW"):
                flags |= os.O_NOFOLLOW
            descriptor = os.open(self.path, flags, 0o600)
            handle = os.fdopen(descriptor, "r+b", buffering=0)
            make_private_file(self.path)
        except OSError as error:
            raise DataRootLockError(
                L.format("Paxclip Server could not open its data-root lock at %s: %s", self.path, error)
            ) from error

        try:
            handle.seek(0, os.SEEK_END)
            if handle.tell() == 0:
                handle.write(b"0\n")
                handle.flush()
            handle.seek(0)
            if os.name == "nt":
                import msvcrt

                msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl

                fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as error:
            handle.close()
            collision_codes = {errno.EACCES, errno.EAGAIN, errno.EDEADLK}
            if isinstance(error, BlockingIOError) or error.errno in collision_codes:
                raise DataRootLockError(
                    L.format("Another Paxclip Server process is already using the data root %s. "
                             "Stop that server before starting another one with the same data root.", self.root)
                ) from error
            raise DataRootLockError(
                L.format("Paxclip Server could not acquire an exclusive lock for data root %s: %s", self.root, error)
            ) from error

        self._handle = handle

    def release(self) -> None:
        handle = self._handle
        if handle is None:
            return
        try:
            handle.seek(0)
            try:
                if os.name == "nt":
                    import msvcrt

                    msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)
                else:
                    import fcntl

                    fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
            except OSError:
                pass
        finally:
            self._handle = None
            handle.close()

    def __enter__(self) -> "DataRootLock":
        self.acquire()
        return self

    def __exit__(self, _exc_type: Any, _exc_value: Any, _traceback: Any) -> None:
        self.release()


def report_data_root_lock_error(error: DataRootLockError) -> int:
    message = str(error)
    logging.error(message)
    print(message, file=sys.stderr)
    return DATA_ROOT_LOCK_EXIT_CODE


def run_with_data_root_lock(settings: Dict[str, Any], action: Callable[[], int]) -> int:
    try:
        with DataRootLock(resolved_data_root(settings)):
            return int(action())
    except DataRootLockError as error:
        return report_data_root_lock_error(error)


def find_openssl() -> str:
    candidates = [shutil.which("openssl")]
    if os.name == "nt":
        program_files = [os.environ.get("ProgramFiles", ""), os.environ.get("ProgramFiles(x86)", "")]
        for root in program_files:
            if root:
                candidates.extend([
                    str(Path(root) / "Git" / "mingw64" / "bin" / "openssl.exe"),
                    str(Path(root) / "Git" / "usr" / "bin" / "openssl.exe"),
                ])
    for candidate in candidates:
        if candidate and Path(candidate).is_file():
            return candidate
    raise RuntimeError(
        L.t("OpenSSL was not found. Install OpenSSL (Git for Windows includes it), then try again.")
    )


def run_openssl(openssl: str, arguments: List[str]) -> str:
    completed = subprocess.run(
        [openssl] + arguments,
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()
        raise RuntimeError(L.format("OpenSSL failed: %s", detail or L.t("unknown error")))
    return completed.stdout.strip()


def _single_certificate_pem(data: bytes, description: str) -> bytes:
    if len(data) > MAX_CA_CERTIFICATE_BYTES:
        raise RuntimeError(L.format("The %s exceeds the %d-byte limit.", description, MAX_CA_CERTIFICATE_BYTES))
    if b"PRIVATE KEY" in data:
        raise RuntimeError(L.format("The %s must not contain private key material.", description))
    match = PEM_CERTIFICATE_PATTERN.fullmatch(data)
    if match is None:
        raise RuntimeError(L.format("The %s must contain exactly one PEM CERTIFICATE block.", description))
    return match.group(1) + b"\n"


def _first_certificate_pem(data: bytes, description: str) -> bytes:
    begin = data.find(b"-----BEGIN CERTIFICATE-----")
    end_marker = b"-----END CERTIFICATE-----"
    end = data.find(end_marker, begin)
    if begin < 0 or end < 0:
        raise RuntimeError(L.format("The %s does not contain a PEM certificate.", description))
    end += len(end_marker)
    return data[begin:end] + b"\n"


def _openssl_certificate_time(value: str) -> datetime:
    try:
        return datetime.strptime(value.strip(), "%b %d %H:%M:%S %Y %Z").replace(tzinfo=timezone.utc)
    except ValueError as error:
        raise RuntimeError(L.format("OpenSSL returned an unrecognized certificate date: %s", value)) from error


def _dns_certificate_name_matches(pattern: str, host: str) -> bool:
    certificate_name = pattern.rstrip(".").lower()
    requested_name = host.rstrip(".").lower()
    if "*" not in certificate_name:
        return certificate_name == requested_name
    certificate_labels = certificate_name.split(".")
    requested_labels = requested_name.split(".")
    return (
        len(certificate_labels) == len(requested_labels)
        and certificate_labels[0] == "*"
        and bool(requested_labels[0])
        and certificate_labels[1:] == requested_labels[1:]
    )


def validate_certificate_host(certificate: Path, host: str) -> None:
    decoder = getattr(getattr(ssl, "_ssl", None), "_test_decode_cert", None)
    if decoder is None:
        raise RuntimeError(L.t("Python cannot inspect the configured HTTPS certificate on this system."))
    try:
        decoded = decoder(str(certificate))
    except (OSError, ssl.SSLError, ValueError) as error:
        raise RuntimeError(L.t("The configured HTTPS certificate could not be inspected.")) from error

    subject_alt_names = list(decoded.get("subjectAltName", ()))
    try:
        requested_ip = ipaddress.ip_address(host)
    except ValueError:
        dns_names = [str(value) for kind, value in subject_alt_names if kind == "DNS"]
        if not dns_names and not subject_alt_names:
            dns_names = [
                str(value)
                for relative_name in decoded.get("subject", ())
                for kind, value in relative_name
                if kind == "commonName"
            ]
        matched = any(_dns_certificate_name_matches(name, host) for name in dns_names)
    else:
        matched = False
        for kind, value in subject_alt_names:
            if kind != "IP Address":
                continue
            try:
                if ipaddress.ip_address(str(value)) == requested_ip:
                    matched = True
                    break
            except ValueError:
                continue
    if not matched:
        raise RuntimeError(L.format("The configured HTTPS certificate is not valid for advertised host %s.", host))


def inspect_private_ca(settings: Dict[str, Any]) -> Dict[str, str] | None:
    configured = str(settings.get("CaFile", "")).strip()
    if not configured:
        return None
    if not has_tls(settings):
        raise RuntimeError(L.t("A private certificate authority can be exported only for an HTTPS server."))

    host = advertised_host(settings).strip().strip("[]")
    if not host or host in {"0.0.0.0", "::"}:
        raise RuntimeError(L.t("Set AdvertiseHost to the DNS name or IP address clients use before exporting a private authority."))

    ca_path = Path(configured).expanduser()
    cert_path = Path(str(settings.get("CertFile", ""))).expanduser()
    if not ca_path.is_file():
        raise RuntimeError(L.t("The configured private certificate authority file was not found."))
    if not cert_path.is_file():
        raise RuntimeError(L.t("The configured HTTPS certificate file was not found."))

    ca_pem = _single_certificate_pem(ca_path.read_bytes(), L.t("private certificate authority"))
    leaf_pem = _first_certificate_pem(cert_path.read_bytes(), L.t("HTTPS certificate file"))
    openssl = find_openssl()
    with tempfile.TemporaryDirectory(prefix="clipman-ca-check-") as staging_text:
        staging = Path(staging_text)
        staged_ca = staging / "authority.crt"
        staged_leaf = staging / "server.crt"
        staged_ca.write_bytes(ca_pem)
        staged_leaf.write_bytes(leaf_pem)

        details = run_openssl(openssl, ["x509", "-in", str(staged_ca), "-noout", "-text"])
        if "CA:TRUE" not in details:
            raise RuntimeError(L.t("The configured authority certificate is not marked as a certificate authority."))
        if "X509v3 Key Usage" in details and "Certificate Sign" not in details:
            raise RuntimeError(L.t("The configured authority certificate cannot sign certificates."))

        date_text = run_openssl(openssl, ["x509", "-in", str(staged_ca), "-noout", "-dates"])
        date_values = dict(line.split("=", 1) for line in date_text.splitlines() if "=" in line)
        if "notBefore" not in date_values or "notAfter" not in date_values:
            raise RuntimeError(L.t("The configured authority certificate does not expose valid dates."))
        now = datetime.now(timezone.utc)
        if now < _openssl_certificate_time(date_values["notBefore"]):
            raise RuntimeError(L.t("The configured authority certificate is not valid yet."))
        if now > _openssl_certificate_time(date_values["notAfter"]):
            raise RuntimeError(L.t("The configured authority certificate has expired."))

        run_openssl(openssl, ["verify", "-CAfile", str(staged_ca), str(staged_leaf)])
        validate_certificate_host(staged_leaf, host)

        canonical_pem = run_openssl(openssl, ["x509", "-in", str(staged_ca), "-outform", "PEM"]) + "\n"
        fingerprint = run_openssl(
            openssl,
            ["x509", "-in", str(staged_ca), "-noout", "-fingerprint", "-sha256"],
        ).partition("=")[2]
        subject = run_openssl(
            openssl,
            ["x509", "-in", str(staged_ca), "-noout", "-subject", "-nameopt", "RFC2253"],
        ).partition("=")[2]

    return {
        "pem": canonical_pem,
        "host": host,
        "fingerprint": fingerprint,
        "subject": subject,
        "expires": date_values["notAfter"],
    }


def warn_if_tls_certificate_expiring(settings: Dict[str, Any], days: int = 30) -> None:
    certificate = str(settings.get("CertFile", "")).strip()
    if not certificate:
        return
    try:
        openssl = find_openssl()
        completed = subprocess.run(
            [openssl, "x509", "-in", certificate, "-noout", "-checkend", str(days * 24 * 60 * 60)],
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        if completed.returncode == 1:
            logging.warning(
                "The Paxclip Server HTTPS certificate expires within %s days. Renew it before clients lose access.",
                days,
            )
        elif completed.returncode != 0:
            detail = (completed.stderr or "").strip()
            logging.warning("Could not check the Paxclip Server HTTPS certificate expiry: %s", detail or "unknown error")
    except Exception as error:
        logging.warning("Could not check the Paxclip Server HTTPS certificate expiry: %s", error)


def tls_certificate_expiry(settings: Dict[str, Any]) -> str:
    certificate = str(settings.get("CertFile", "")).strip()
    if not certificate:
        return ""
    try:
        return run_openssl(find_openssl(), ["x509", "-in", certificate, "-noout", "-enddate"]).partition("=")[2]
    except Exception:
        return ""


def _usable_certificate_ip(value: str) -> str:
    clean = (value or "").strip().split("%", 1)[0].split("/", 1)[0]
    try:
        address = ipaddress.ip_address(clean)
    except ValueError:
        return ""
    if address.is_unspecified or address.is_multicast or address.is_loopback:
        return ""
    return str(address)


def _append_certificate_ip(values: List[str], value: str) -> None:
    clean = _usable_certificate_ip(value)
    if clean and clean not in values:
        values.append(clean)


def _interface_command_addresses(command: List[str], style: str) -> List[str]:
    try:
        completed = subprocess.run(
            command,
            check=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired):
        return []
    if completed.returncode != 0:
        return []

    values: List[str] = []
    for line in completed.stdout.splitlines():
        parts = line.split()
        if style == "plain":
            for part in parts:
                _append_certificate_ip(values, part)
        elif style == "ip":
            for index, part in enumerate(parts[:-1]):
                if part in {"inet", "inet6"}:
                    _append_certificate_ip(values, parts[index + 1])
        elif style == "ifconfig" and parts and parts[0] in {"inet", "inet6"} and len(parts) > 1:
            _append_certificate_ip(values, parts[1])
    return values


def discover_certificate_ip_addresses() -> List[str]:
    """Return active non-loopback interface addresses suitable for IP SAN entries."""
    values: List[str] = []
    try:
        for result in socket.getaddrinfo(socket.gethostname(), None, socket.AF_UNSPEC, socket.SOCK_STREAM):
            _append_certificate_ip(values, str(result[4][0]))
    except (OSError, socket.gaierror):
        pass

    if os.name == "nt":
        command = [
            "powershell.exe",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            "[System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | "
            "Where-Object { $_.OperationalStatus -eq [System.Net.NetworkInformation.OperationalStatus]::Up } | "
            "ForEach-Object { $_.GetIPProperties().UnicastAddresses | ForEach-Object { $_.Address.IPAddressToString } }",
        ]
        discovered = _interface_command_addresses(command, "plain")
    elif sys.platform == "darwin":
        discovered = _interface_command_addresses(["/sbin/ifconfig"], "ifconfig")
    else:
        discovered = _interface_command_addresses(["ip", "-o", "address", "show", "up"], "ip")
        if not discovered:
            discovered = _interface_command_addresses(["hostname", "-I"], "plain")
    for value in discovered:
        _append_certificate_ip(values, value)
    return sorted(values, key=lambda value: (ipaddress.ip_address(value).version, ipaddress.ip_address(value).packed))


def prompt_certificate_names(
    detected_ips: List[str],
    read: Callable[[str], str] = input,
    write: Callable[[str], None] = print,
) -> Tuple[List[str], List[str]]:
    selected_ips: List[str] = []
    if detected_ips:
        write(L.t("Detected non-loopback IP addresses:"))
        for value in detected_ips:
            write(f"  {value}")
        while True:
            answer = read(L.t("Include all detected addresses in the certificate? [Y/n] ")).strip().lower()
            if answer in {"", "y", "yes"}:
                selected_ips.extend(detected_ips)
                break
            if answer in {"n", "no"}:
                break
            write(L.t("Please answer yes or no."))
    else:
        write(L.t("No non-loopback IP addresses were detected. Localhost remains included automatically."))

    raw_hosts = read(L.t("Additional hostnames, comma-separated (blank for none): "))
    hosts = [value.strip() for value in raw_hosts.split(",") if value.strip()]
    return hosts, selected_ips


def normalized_certificate_names(settings: Dict[str, Any], extra_hosts: List[str], extra_ips: List[str]) -> Tuple[List[str], List[str]]:
    dns_names: List[str] = []
    ip_addresses: List[str] = []

    def add(value: str, force_ip: bool = False) -> None:
        clean = (value or "").strip().rstrip(".")
        if not clean or clean in {"0.0.0.0", "::"}:
            return
        try:
            address = str(ipaddress.ip_address(clean))
            if address not in ip_addresses:
                ip_addresses.append(address)
            return
        except ValueError:
            if force_ip:
                raise ValueError(L.format("Invalid certificate IP address: %s", clean))
        labels = clean.split(".")
        if len(clean) > 253 or any(
            not label
            or len(label) > 63
            or not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?", label)
            for label in labels
        ):
            raise ValueError(L.format("Invalid certificate DNS name: %s", clean))
        lowered = clean.lower()
        if lowered not in dns_names:
            dns_names.append(lowered)

    add(str(settings.get("Host", "")))
    add(str(settings.get("AdvertiseHost", "")))
    add(socket.gethostname())
    add("localhost")
    add("127.0.0.1", True)
    add("::1", True)
    for host in extra_hosts:
        add(host)
    for address in extra_ips:
        add(address, True)
    if not dns_names and not ip_addresses:
        raise ValueError(L.t("No usable DNS name or IP address was available for the server certificate."))
    return dns_names, ip_addresses


def create_tls_certificate(
    config_path: Path,
    settings: Dict[str, Any],
    extra_hosts: List[str],
    extra_ips: List[str],
    new_ca: bool,
) -> Dict[str, str]:
    openssl = find_openssl()
    dns_names, ip_addresses = normalized_certificate_names(settings, extra_hosts, extra_ips)
    tls_dir = config_path.parent / "tls"
    make_private_dir(tls_dir)
    ca_key = tls_dir / "clipvault-server-ca.key"
    ca_cert = tls_dir / "clipvault-server-ca.crt"
    server_key = tls_dir / "clipvault-server.key"
    server_cert = tls_dir / "clipvault-server.crt"
    fullchain = tls_dir / "clipvault-server-fullchain.crt"

    with tempfile.TemporaryDirectory(prefix="clipman-cert-", dir=str(tls_dir)) as staging_text:
        staging = Path(staging_text)
        staged_ca_key = staging / ca_key.name
        staged_ca_cert = staging / ca_cert.name
        staged_server_key = staging / server_key.name
        staged_server_cert = staging / server_cert.name
        staged_fullchain = staging / fullchain.name

        if ca_key.exists() and ca_cert.exists() and not new_ca:
            shutil.copy2(ca_key, staged_ca_key)
            shutil.copy2(ca_cert, staged_ca_cert)
        else:
            ca_config = staging / "ca.cnf"
            ca_config.write_text(
                "[req]\n"
                "prompt = no\n"
                "distinguished_name = subject\n"
                "x509_extensions = ca_extensions\n"
                "[subject]\n"
                "CN = Paxclip Server Private CA\n"
                "[ca_extensions]\n"
                "basicConstraints = critical,CA:TRUE,pathlen:0\n"
                "keyUsage = critical,keyCertSign,cRLSign\n"
                "subjectKeyIdentifier = hash\n",
                encoding="ascii",
            )
            run_openssl(openssl, [
                "req", "-x509", "-newkey", "rsa:4096", "-nodes", "-sha256", "-days", "3650",
                "-config", str(ca_config), "-keyout", str(staged_ca_key), "-out", str(staged_ca_cert),
            ])

        san_values = [f"DNS:{name}" for name in dns_names] + [f"IP:{address}" for address in ip_addresses]
        leaf_config = staging / "server.cnf"
        leaf_config.write_text(
            "[server_extensions]\n"
            "basicConstraints = critical,CA:FALSE\n"
            "keyUsage = critical,digitalSignature,keyEncipherment\n"
            "extendedKeyUsage = serverAuth\n"
            f"subjectAltName = {','.join(san_values)}\n"
            "subjectKeyIdentifier = hash\n"
            "authorityKeyIdentifier = keyid,issuer\n",
            encoding="ascii",
        )
        request = staging / "server.csr"
        run_openssl(openssl, [
            "req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256",
            "-subj", "/CN=Paxclip Server", "-keyout", str(staged_server_key), "-out", str(request),
        ])
        run_openssl(openssl, [
            "x509", "-req", "-in", str(request), "-CA", str(staged_ca_cert), "-CAkey", str(staged_ca_key),
            "-CAcreateserial", "-days", "397", "-sha256", "-extfile", str(leaf_config),
            "-extensions", "server_extensions", "-out", str(staged_server_cert),
        ])
        run_openssl(openssl, ["verify", "-CAfile", str(staged_ca_cert), str(staged_server_cert)])
        details = run_openssl(openssl, ["x509", "-in", str(staged_server_cert), "-noout", "-text"])
        if "TLS Web Server Authentication" not in details or "CA:FALSE" not in details:
            raise RuntimeError(L.t("The generated server certificate failed its usage checks."))
        staged_fullchain.write_bytes(staged_server_cert.read_bytes() + staged_ca_cert.read_bytes())

        for path in [staged_ca_key, staged_server_key]:
            make_private_file(path)
        for source, target in [
            (staged_ca_key, ca_key),
            (staged_ca_cert, ca_cert),
            (staged_server_key, server_key),
            (staged_server_cert, server_cert),
            (staged_fullchain, fullchain),
        ]:
            os.replace(str(source), str(target))
        make_private_file(ca_key)
        make_private_file(server_key)

    settings["CaFile"] = str(ca_cert.resolve())
    settings["CertFile"] = str(fullchain.resolve())
    settings["KeyFile"] = str(server_key.resolve())
    save_settings(config_path, settings)
    write_connection_info(config_path, settings)
    write_connection_config(config_path, settings)
    fingerprint = run_openssl(
        openssl,
        ["x509", "-in", str(ca_cert), "-noout", "-fingerprint", "-sha256"],
    ).partition("=")[2]
    expiry = run_openssl(openssl, ["x509", "-in", str(server_cert), "-noout", "-enddate"]).partition("=")[2]
    return {
        "authority": str(ca_cert),
        "certificate": str(server_cert),
        "fingerprint": fingerprint,
        "expires": expiry,
    }


class CertificateShareHandler(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self) -> None:
        self._send_certificate(False)

    def do_GET(self) -> None:
        self._send_certificate(True)

    def log_message(self, fmt: str, *args: Any) -> None:
        logging.info("Certificate share %s - %s", self.client_address[0], fmt % args)

    def _send_certificate(self, include_body: bool) -> None:
        if self.path != self.server.download_path:  # type: ignore[attr-defined]
            self.send_error(404)
            return
        data = self.server.certificate_data  # type: ignore[attr-defined]
        self.send_response(200)
        self.send_header("Content-Type", "application/x-x509-ca-cert")
        self.send_header("Content-Disposition", 'attachment; filename="clipvault-server-ca.crt"')
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if include_body:
            self.wfile.write(data)
            self.server.downloaded.set()  # type: ignore[attr-defined]
            logging.info("Certificate authority downloaded by %s; sharing will stop.", self.client_address[0])


def share_certificate_authority(settings: Dict[str, Any], bind_override: str, minutes: int) -> int:
    configured = str(settings.get("CaFile", "")).strip()
    if not configured:
        cert_value = str(settings.get("CertFile", "")).strip()
        if cert_value:
            configured = str(Path(cert_value).expanduser().parent / "clipvault-server-ca.crt")
    ca_path = Path(configured).expanduser()
    if not ca_path.is_file():
        raise RuntimeError(L.t("The certificate authority was not found. Create the HTTPS certificate first."))
    certificate_data = ca_path.read_bytes()
    if b"BEGIN CERTIFICATE" not in certificate_data or b"PRIVATE KEY" in certificate_data:
        raise RuntimeError(L.t("The configured authority file is not a public PEM certificate."))

    bind_host = (bind_override or str(settings.get("Host", ""))).strip() or "127.0.0.1"
    advertised = (str(settings.get("AdvertiseHost", "")).strip() or bind_host).strip()
    if advertised in {"0.0.0.0", "::"}:
        raise RuntimeError(L.t("Set AdvertiseHost, or pass --share-host with an address the client can reach."))
    server = None
    last_error: Exception | None = None
    for _ in range(20):
        try:
            server = http.server.HTTPServer((bind_host, random_high_port()), CertificateShareHandler)
            break
        except OSError as error:
            last_error = error
    if server is None:
        raise RuntimeError(L.format("Could not open a temporary certificate sharing port: %s", last_error))

    server.download_path = "/clipman-ca-" + secrets.token_urlsafe(18) + ".crt"  # type: ignore[attr-defined]
    server.certificate_data = certificate_data  # type: ignore[attr-defined]
    server.downloaded = Event()  # type: ignore[attr-defined]
    host_for_url = f"[{advertised}]" if ":" in advertised and not advertised.startswith("[") else advertised
    url = f"http://{host_for_url}:{server.server_port}{server.download_path}"  # type: ignore[attr-defined]
    openssl = find_openssl()
    fingerprint = run_openssl(
        openssl,
        ["x509", "-in", str(ca_path), "-noout", "-fingerprint", "-sha256"],
    ).partition("=")[2]
    print(L.format("Certificate URL: %s", url), flush=True)
    print(L.format("SHA-256 fingerprint: %s", fingerprint), flush=True)
    print(L.format("Sharing stops after the first download or %d minute%s.", minutes, "" if minutes == 1 else "s"), flush=True)
    logging.info("Certificate authority sharing started on %s for at most %s minutes.", url, minutes)
    deadline = time.monotonic() + minutes * 60
    try:
        while not server.downloaded.is_set():  # type: ignore[attr-defined]
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            server.timeout = min(1.0, remaining)
            server.handle_request()
    finally:
        server.server_close()
    reason = L.t("download completed") if server.downloaded.is_set() else L.t("time limit reached")  # type: ignore[attr-defined]
    logging.info("Certificate authority sharing stopped: %s.", reason)
    print(L.format("Certificate sharing stopped: %s.", reason), flush=True)
    return 0


def default_connection_info_path(config_path: Path) -> Path:
    return config_path.parent / "clipvault-server-connection.txt"


def default_connection_config_path(config_path: Path) -> Path:
    return config_path.parent / "clipvault-server-connection.clpconf"


def client_connection_endpoint(settings: Dict[str, Any]) -> Tuple[str, str, int]:
    public_url = str(settings.get("AdvertiseUrl", "")).strip()
    if public_url:
        address = validate_advertise_url(public_url)
        parsed = urlparse(address)
        return address, str(parsed.hostname), parsed.port or 443
    scheme = "https" if has_tls(settings) else "clipman"
    host = advertised_host(settings)
    host_for_url = f"[{host}]" if ":" in host and not host.startswith("[") else host
    return f"{scheme}://{host_for_url}:{settings['Port']}", host, int(settings["Port"])


def client_server_address(settings: Dict[str, Any]) -> str:
    return client_connection_endpoint(settings)[0]


@lru_cache(maxsize=1)
def embedded_web_assets(bundle: str) -> Dict[str, bytes]:
    if len(bundle) > MAX_WEB_BUNDLE_BYTES:
        raise ValueError("Embedded browser bundle is too large.")
    try:
        decoder = zlib.decompressobj()
        raw = decoder.decompress(base64.b64decode(bundle, validate=True), MAX_WEB_BUNDLE_BYTES + 1)
        if len(raw) > MAX_WEB_BUNDLE_BYTES or not decoder.eof or decoder.unused_data:
            raise ValueError("Invalid browser bundle size or container.")
        encoded = json.loads(raw)
        assets = {name: base64.b64decode(encoded[name], validate=True) for name in WEB_ASSETS}
        manifest = json.loads(base64.b64decode(encoded['browser-assets.json'], validate=True))
        if manifest['serverVersion'] != APP_VERSION:
            raise ValueError("Browser bundle version differs from the server.")
        for name, data in assets.items():
            if len(data) > MAX_WEB_ASSET_BYTES or hashlib.sha256(data).hexdigest() != manifest['sha256'][name]:
                raise ValueError("Browser bundle integrity check failed.")
        return assets
    except (KeyError, TypeError, ValueError, zlib.error) as exc:
        raise ValueError("Embedded browser assets are invalid; reinstall the server package.") from exc


def open_web_asset(name: str) -> Tuple[Any, int]:
    if WEB_BUNDLE:
        data = embedded_web_assets(WEB_BUNDLE)[name]
        return io.BytesIO(data), len(data)
    asset = WEB_ASSET_ROOT / name
    if asset.is_symlink() or not asset.is_file():
        raise ValueError("Browser assets are missing or invalid; install the complete server package.")
    source = asset.open('rb')
    size = os.fstat(source.fileno()).st_size
    if size > MAX_WEB_ASSET_BYTES:
        source.close()
        raise ValueError("Browser asset is too large.")
    return source, size


def validate_web_client(settings: Dict[str, Any]) -> str:
    address = validate_advertise_url(client_server_address(settings))
    proxies = settings.get("WebProxyAddresses", [])
    if not isinstance(proxies, list):
        raise ValueError(L.t("WebProxyAddresses must be a list of explicit proxy IP addresses."))
    for proxy in proxies:
        ipaddress.ip_address(proxy)
    if not has_tls(settings) and not proxies:
        raise ValueError(L.t("Browser access requires direct HTTPS or explicitly trusted HTTPS proxy IP addresses."))
    for name in WEB_ASSETS:
        source, _ = open_web_asset(name)
        source.close()
    return address


def write_connection_info(config_path: Path, settings: Dict[str, Any]) -> Path:
    target = default_connection_info_path(config_path)
    make_private_dir(target.parent)
    authority = inspect_private_ca(settings)
    address, _host, port = client_connection_endpoint(settings)
    lines = [
        L.t("Paxclip Server connection details"),
        "",
        L.format("Server address: %s", address),
        L.format("Port: %s", port),
        L.format("Token: %s", settings['AuthToken']),
    ]
    if authority is not None:
        lines.extend([
            "",
            L.format("Private CA host: %s", authority['host']),
            L.format("Private CA subject: %s", authority['subject']),
            L.format("Private CA expires: %s", authority['expires']),
            L.format("Private CA SHA-256 fingerprint: %s", authority['fingerprint']),
        ])
    lines.extend([
        "",
        L.t("Keep this file private. After every Paxclip client has been configured,"),
        L.t("delete this file or move the details to your password manager."),
    ])
    tmp = target.with_suffix(target.suffix + ".tmp")
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    make_private_file(tmp)
    tmp.replace(target)
    make_private_file(target)
    return target


def connection_config_document(settings: Dict[str, Any]) -> Dict[str, Any]:
    authority = inspect_private_ca(settings)
    address, host, port = client_connection_endpoint(settings)
    document = {
        "clipman": "server-connection",
        "version": 1,
        "address": address,
        "host": host,
        "port": port,
        "token": str(settings["AuthToken"]),
    }
    if authority is not None:
        document["ca_cert_pem"] = authority["pem"]
    return document


def connection_config_bytes(settings: Dict[str, Any]) -> bytes:
    return (json.dumps(connection_config_document(settings), indent=2, sort_keys=True) + "\n").encode("utf-8")


def write_connection_config(config_path: Path, settings: Dict[str, Any]) -> Path:
    target = default_connection_config_path(config_path)
    make_private_dir(target.parent)
    document = connection_config_document(settings)
    tmp = target.with_suffix(target.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(document, f, indent=2, sort_keys=True)
        f.write("\n")
    make_private_file(tmp)
    tmp.replace(target)
    make_private_file(target)
    return target


def maybe_write_connection_info(config_path: Path, settings: Dict[str, Any], settings_created: bool, force: bool) -> Path | None:
    target = default_connection_info_path(config_path)
    if force or settings_created or target.exists():
        try:
            return write_connection_info(config_path, settings)
        except RuntimeError:
            if force:
                raise
            logging.warning("The existing connection information was preserved because the configured private authority could not be validated.", exc_info=True)
    return None


def maybe_write_connection_config(config_path: Path, settings: Dict[str, Any], settings_created: bool, force: bool) -> Path | None:
    target = default_connection_config_path(config_path)
    legacy = default_connection_info_path(config_path)
    if force or settings_created or target.exists() or legacy.exists():
        try:
            return write_connection_config(config_path, settings)
        except RuntimeError:
            if force:
                raise
            logging.warning("The existing connection file was preserved because the configured private authority could not be validated.", exc_info=True)
    return None


def relay_query_value(query: Dict[str, List[str]], name: str) -> str:
    values = query.get(name) or []
    return str(values[0]) if values else ""


def relay_enabled(settings: Dict[str, Any]) -> bool:
    return settings.get("RelayEnabled") is True


def relay_root(settings: Dict[str, Any]) -> Path:
    return Path(settings["DatabasePath"]).parent / "Relay"


def relay_pairing_root(settings: Dict[str, Any]) -> Path:
    return relay_root(settings) / RELAY_PAIRING_DIR


def relay_transfer_root(settings: Dict[str, Any], transfer_id: str) -> Path:
    root = relay_root(settings).expanduser().resolve(strict=False)
    path = (root / validated_relay_transfer_id(transfer_id)).resolve(strict=False)
    try:
        path.relative_to(root)
    except ValueError as error:
        raise ValueError("Paxclip relay path escapes the configured relay root.") from error
    return path


def relay_limits(settings: Dict[str, Any]) -> Dict[str, int]:
    return {
        "MaxTotalBytes": max(1, int(settings.get("RelayMaxTotalBytes", 2 * 1024 * 1024 * 1024))),
        "MaxChunkBytes": max(1024, int(settings.get("RelayMaxChunkBytes", 4 * 1024 * 1024))),
        "MaxEnvelopeBytes": max(4096, int(settings.get("RelayMaxEnvelopeBytes", 64 * 1024))),
        "DefaultTtlHours": relay_clamped_ttl(settings.get("RelayDefaultTtlHours", 24)),
        "EventsWaitMaxSeconds": max(0, min(int(settings.get("RelayEventsWaitMaxSeconds", 25)), RELAY_MAX_DEVICES_PER_EVENT_WAIT)),
        "SweepIntervalSeconds": max(5, int(settings.get("RelaySweepIntervalSeconds", 300))),
    }


def relay_clamped_ttl(value: Any) -> int:
    try:
        hours = int(value)
    except (TypeError, ValueError):
        hours = 24
    return max(RELAY_MIN_TTL_HOURS, min(hours, RELAY_MAX_TTL_HOURS))


def validated_relay_transfer_id(value: str) -> str:
    if not RELAY_TRANSFER_ID_PATTERN.fullmatch(str(value or "")):
        raise ValueError("Invalid relay transfer ID.")
    return value


def validated_relay_device_id(value: str) -> str:
    text = str(value or "").strip()
    if not RELAY_DEVICE_ID_PATTERN.fullmatch(text):
        raise ValueError("Invalid relay device ID.")
    return text


def validated_relay_cert_pin(value: str) -> str:
    text = str(value or "").strip()
    if not RELAY_CERT_PIN_PATTERN.fullmatch(text):
        raise ValueError("Invalid relay certificate pin.")
    return text


def validated_relay_chunk_index(value: str) -> int:
    if not RELAY_CHUNK_INDEX_PATTERN.fullmatch(str(value or "")):
        raise ValueError("Invalid relay chunk index.")
    index = int(value)
    if index > 999999:
        raise ValueError("Invalid relay chunk index.")
    return index


def validated_relay_base64(value: str, field: str, max_bytes: int) -> str:
    text = str(value or "").strip()
    if not text or not RELAY_BASE64_PATTERN.fullmatch(text):
        raise ValueError(f"Relay field {field} must be base64.")
    try:
        decoded = base64.b64decode(text, validate=True)
    except (binascii.Error, ValueError) as error:
        raise ValueError(f"Relay field {field} must be base64.") from error
    if len(decoded) > max_bytes:
        raise ValueError(f"Relay field {field} exceeds {max_bytes} bytes.")
    return text


def relay_index_path(settings: Dict[str, Any]) -> Path:
    return relay_root(settings) / RELAY_INDEX_FILE


def relay_load_index(settings: Dict[str, Any]) -> Dict[str, Any]:
    path = relay_index_path(settings)
    if not path.exists():
        return {"Cursor": 0, "LastSweepUnixMs": 0}
    try:
        with path.open("r", encoding="utf-8-sig") as f:
            value = json.load(f)
        if isinstance(value, dict):
            value.setdefault("Cursor", 0)
            value.setdefault("LastSweepUnixMs", 0)
            return value
    except Exception:
        logging.warning("Could not read the relay index; starting a new one: %s", path)
    return {"Cursor": 0, "LastSweepUnixMs": 0}


def relay_save_index(settings: Dict[str, Any], index: Dict[str, Any]) -> None:
    root = relay_root(settings)
    make_private_dir(root)
    path = relay_index_path(settings)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(index, f, indent=2, sort_keys=True)
    make_private_file(tmp)
    tmp.replace(path)
    make_private_file(path)


def relay_events_path(settings: Dict[str, Any]) -> Path:
    return relay_root(settings) / RELAY_EVENTS_FILE


def relay_append_event(settings: Dict[str, Any], event: Dict[str, Any]) -> int:
    """Appends one event for the given device targets and returns its cursor.

    The caller holds the relay lock, so cursor allocation and the append cannot interleave with
    another request on the same server.
    """
    index = relay_load_index(settings)
    cursor = int(index.get("Cursor", 0)) + 1
    index["Cursor"] = cursor
    relay_save_index(settings, index)
    record = dict(event)
    record["Cursor"] = cursor
    record["CreatedUnixMs"] = now_ms()
    path = relay_events_path(settings)
    make_private_dir(path.parent)
    with path.open("a", encoding="utf-8") as f:
        f.write(json.dumps(record, sort_keys=True) + "\n")
    make_private_file(path)
    return cursor


def relay_read_event_lines(settings: Dict[str, Any], since: int, device_id: str) -> List[Dict[str, Any]]:
    path = relay_events_path(settings)
    if not path.exists():
        return []
    out: List[Dict[str, Any]] = []
    try:
        with path.open("r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    record = json.loads(line)
                except ValueError:
                    continue
                cursor = int(record.get("Cursor", 0))
                if cursor <= since:
                    continue
                recipients = record.get("Recipients") or []
                if device_id and device_id not in recipients:
                    continue
                out.append(record)
    except OSError as error:
        logging.warning("Could not read relay events: %s", type(error).__name__)
    return out


def relay_wait_for_events(settings: Dict[str, Any], device_id: str, since: int, wait_seconds: int) -> Tuple[int, List[Dict[str, Any]]]:
    """Long-poll for this device's events, bounded by the configured wait and the transfer TTLs."""
    deadline = time.monotonic() + max(0, wait_seconds)
    while True:
        events = relay_read_event_lines(settings, since, device_id)
        if events:
            return int(events[-1].get("Cursor", since)), events
        if time.monotonic() >= deadline:
            return since, []
        time.sleep(0.25)


def relay_transfer_state_path(settings: Dict[str, Any], transfer_id: str) -> Path:
    return relay_transfer_root(settings, transfer_id) / RELAY_STATE_FILE


def relay_envelope_path(settings: Dict[str, Any], transfer_id: str) -> Path:
    return relay_transfer_root(settings, transfer_id) / RELAY_ENVELOPE_FILE


def relay_load_state(settings: Dict[str, Any], transfer_id: str) -> Dict[str, Any]:
    path = relay_transfer_state_path(settings, transfer_id)
    if not path.exists():
        return {}
    try:
        with path.open("r", encoding="utf-8-sig") as f:
            value = json.load(f)
        return value if isinstance(value, dict) else {}
    except Exception:
        logging.warning("Could not read a relay transfer state: %s", path)
        return {}


def relay_save_state(settings: Dict[str, Any], transfer_id: str, state: Dict[str, Any]) -> None:
    path = relay_transfer_state_path(settings, transfer_id)
    make_private_dir(path.parent)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(state, f, indent=2, sort_keys=True)
    make_private_file(tmp)
    tmp.replace(path)
    make_private_file(path)


def relay_chunk_path(settings: Dict[str, Any], transfer_id: str, entry_index: int, chunk_index: int) -> Path:
    root = relay_transfer_root(settings, transfer_id)
    path = (root / "chunks" / str(entry_index) / f"{chunk_index}.bin").resolve(strict=False)
    try:
        path.relative_to(root)
    except ValueError as error:
        raise ValueError("Paxclip relay chunk path escapes the transfer folder.") from error
    return path


def relay_usage_bytes(settings: Dict[str, Any]) -> int:
    root = relay_root(settings)
    total = 0
    if not root.exists():
        return 0
    for path in root.rglob("*"):
        try:
            if path.is_file():
                total += path.stat().st_size
        except OSError:
            continue
    return total


def relay_transfer_bytes(settings: Dict[str, Any], transfer_id: str) -> int:
    root = relay_transfer_root(settings, transfer_id)
    total = 0
    if not root.exists():
        return 0
    for path in root.rglob("*"):
        try:
            if path.is_file():
                total += path.stat().st_size
        except OSError:
            continue
    return total


def relay_purge_transfer(settings: Dict[str, Any], transfer_id: str) -> bool:
    root = relay_transfer_root(settings, transfer_id)
    if not root.exists():
        return False
    shutil.rmtree(root, ignore_errors=True)
    return True


def relay_active_transfers(settings: Dict[str, Any]) -> List[Dict[str, Any]]:
    root = relay_root(settings)
    if not root.exists():
        return []
    out: List[Dict[str, Any]] = []
    for path in root.iterdir():
        if not path.is_dir() or path.name == RELAY_PAIRING_DIR:
            continue
        if not RELAY_TRANSFER_ID_PATTERN.fullmatch(path.name):
            continue
        state = relay_load_state(settings, path.name)
        if not state:
            continue
        out.append(state)
    return out


def relay_sweep_transfers(settings: Dict[str, Any], now: int | None = None) -> Dict[str, int]:
    """Drops expired transfers, then evicts the oldest ones until the quota fits again."""
    if not relay_enabled(settings):
        return {"Expired": 0, "Evicted": 0, "PrunedEvents": 0}
    timestamp = now_ms() if now is None else int(now)
    limits = relay_limits(settings)
    expired = 0
    evicted = 0
    states = relay_active_transfers(settings)
    for state in states:
        expires = int(state.get("ExpiresUnixMs", 0))
        if expires and expires <= timestamp:
            if relay_purge_transfer(settings, str(state.get("TransferId", ""))):
                expired += 1
    states = [state for state in relay_active_transfers(settings)]
    used = relay_usage_bytes(settings)
    if used > limits["MaxTotalBytes"]:
        states.sort(key=lambda item: (int(item.get("ExpiresUnixMs", 0)), int(item.get("CreatedUnixMs", 0))))
        for state in states:
            if used <= limits["MaxTotalBytes"]:
                break
            transfer_id = str(state.get("TransferId", ""))
            freed = relay_transfer_bytes(settings, transfer_id)
            if relay_purge_transfer(settings, transfer_id):
                evicted += 1
                used -= freed
    pruned = _relay_prune_events(settings, timestamp)
    index = relay_load_index(settings)
    index["LastSweepUnixMs"] = timestamp
    relay_save_index(settings, index)
    return {"Expired": expired, "Evicted": evicted, "PrunedEvents": pruned}


def _relay_prune_events(settings: Dict[str, Any], timestamp: int) -> int:
    """Removes events whose transfer has already been purged and is older than the longest TTL."""
    path = relay_events_path(settings)
    if not path.exists():
        return 0
    horizon = timestamp - RELAY_MAX_TTL_HOURS * 3600 * 1000
    kept: List[str] = []
    removed = 0
    try:
        with path.open("r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    record = json.loads(line)
                    created = int(record.get("CreatedUnixMs", 0))
                except ValueError:
                    removed += 1
                    continue
                transfer_id = str(record.get("TransferId", ""))
                still_there = bool(transfer_id) and relay_transfer_state_path(settings, transfer_id).exists()
                if created and created <= horizon and not still_there:
                    removed += 1
                    continue
                kept.append(line)
    except OSError:
        return 0
    if removed:
        make_private_dir(path.parent)
        tmp = path.with_suffix(path.suffix + ".tmp")
        with tmp.open("w", encoding="utf-8") as f:
            for line in kept:
                f.write(line + "\n")
        make_private_file(tmp)
        tmp.replace(path)
        make_private_file(path)
    return removed


def relay_maybe_sweep(settings: Dict[str, Any]) -> None:
    """Sweeps at most once per configured interval, so a busy server stays cheap."""
    limits = relay_limits(settings)
    index = relay_load_index(settings)
    last = int(index.get("LastSweepUnixMs", 0))
    if last and now_ms() - last < limits["SweepIntervalSeconds"] * 1000:
        return
    relay_sweep_transfers(settings)


def relay_purge_all(settings: Dict[str, Any]) -> None:
    root = relay_root(settings)
    if root.exists():
        shutil.rmtree(root, ignore_errors=True)


def relay_pairing_path(settings: Dict[str, Any], token: str) -> Path:
    root = relay_pairing_root(settings).resolve(strict=False)
    if not re.fullmatch(r"[A-Za-z0-9_-]{32,128}", str(token or "")):
        raise ValueError("Invalid relay pairing token.")
    path = (root / f"{token}.json").resolve(strict=False)
    try:
        path.relative_to(relay_root(settings).resolve(strict=False))
    except ValueError as error:
        raise ValueError("Paxclip relay pairing path escapes the relay root.") from error
    return path


def relay_load_pairing(settings: Dict[str, Any], token: str) -> Dict[str, Any]:
    path = relay_pairing_path(settings, token)
    if not path.exists():
        return {}
    try:
        with path.open("r", encoding="utf-8-sig") as f:
            value = json.load(f)
        return value if isinstance(value, dict) else {}
    except Exception:
        logging.warning("Could not read a relay pairing record: %s", path)
        return {}


def relay_save_pairing(settings: Dict[str, Any], token: str, record: Dict[str, Any]) -> None:
    path = relay_pairing_path(settings, token)
    make_private_dir(path.parent)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(record, f, indent=2, sort_keys=True)
    make_private_file(tmp)
    tmp.replace(path)
    make_private_file(path)


def relay_public_pairing(record: Dict[str, Any]) -> Dict[str, Any]:
    """Strips nothing secret: the server never holds a private key, so the whole record is public."""
    return {
        "Version": int(record.get("Version", 1)),
        "PairToken": str(record.get("PairToken", "")),
        "ExpiresUnixMs": int(record.get("ExpiresUnixMs", 0)),
        "Owner": dict(record.get("Owner") or {}),
        "Claim": dict(record.get("Claim") or {}),
        "Claimed": bool(record.get("Claim")),
    }

def status(settings: Dict[str, Any], server: Any | None = None) -> Dict[str, Any]:
    runtime = server.runtime_summary() if server is not None and hasattr(server, "runtime_summary") else {}
    return {
        "Status": "ok",
        "Version": APP_VERSION,
        "Machine": os.uname().nodename if hasattr(os, "uname") else "",
        "DatabaseRevision": "",
        "DatabaseLength": 0,
        "DatabaseModifiedUnixMs": 0,
        "ListenPrefix": listen_prefix(settings),
        "TlsEnabled": has_tls(settings),
        "TlsCertificateExpires": str(settings.get("_TlsCertificateExpires", "")),
        "BackupRetentionHours": int(settings["BackupRetentionHours"]),
        "MaxBackups": int(settings["MaxBackups"]),
        "RelayEnabled": relay_enabled(settings),
        "RelayMaxTotalBytes": relay_limits(settings)["MaxTotalBytes"],
        "RelayDefaultTtlHours": relay_limits(settings)["DefaultTtlHours"],
        "RelayMaxChunkBytes": relay_limits(settings)["MaxChunkBytes"],
        "RelayUsedBytes": relay_usage_bytes(settings) if relay_enabled(settings) else 0,
        "Runtime": runtime,
    }


def validated_database_id(database_id: str) -> str:
    if not DATABASE_ID_PATTERN.fullmatch(database_id):
        raise ValueError("Invalid Paxclip database ID.")
    return database_id


def database_bucket_path(settings: Dict[str, Any], database_id: str) -> Path:
    root = database_root(settings).expanduser().resolve(strict=False)
    bucket = (root / validated_database_id(database_id)).resolve(strict=False)
    try:
        bucket.relative_to(root)
    except ValueError as error:
        raise ValueError("Paxclip database path escapes the configured data root.") from error
    return bucket


def database_path(settings: Dict[str, Any], database_id: str) -> Path:
    return database_bucket_path(settings, database_id) / "clipvault-history.clipdb"


def database_root(settings: Dict[str, Any]) -> Path:
    return Path(settings["DatabasePath"]).parent / "Databases"


def deleted_database_root(settings: Dict[str, Any]) -> Path:
    return Path(settings["DatabasePath"]).parent / "DeletedDatabases"


def database_metadata_path(db: Path) -> Path:
    return db.parent / METADATA_FILE


def load_database_metadata(db: Path) -> Dict[str, Any]:
    path = database_metadata_path(db)
    if not path.exists():
        return {}
    try:
        with path.open("r", encoding="utf-8-sig") as f:
            value = json.load(f)
        return value if isinstance(value, dict) else {}
    except Exception:
        logging.warning("Could not read database metadata: %s", path)
        return {}


def save_database_metadata(db: Path, metadata: Dict[str, Any]) -> None:
    make_private_dir(db.parent)
    path = database_metadata_path(db)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(metadata, f, indent=2, sort_keys=True)
    make_private_file(tmp)
    tmp.replace(path)
    make_private_file(path)


def touch_database(settings: Dict[str, Any], database_id: str, event: str) -> None:
    db = database_path(settings, database_id)
    metadata = load_database_metadata(db)
    timestamp = now_ms()
    previous_seen = int(metadata.get("LastSeenUnixMs", 0) or 0)
    is_new = not metadata
    should_save = is_new or event == "write" or timestamp - previous_seen >= METADATA_TOUCH_INTERVAL_MS
    metadata.setdefault("DatabaseId", database_id)
    metadata.setdefault("FirstSeenUnixMs", timestamp)
    metadata["LastSeenUnixMs"] = timestamp
    metadata["LastEvent"] = event
    if event == "write":
        metadata["LastWrittenUnixMs"] = timestamp
    if should_save:
        save_database_metadata(db, metadata)


def database_id_from_path(path: str) -> str:
    prefix = "/api/v1/database/"
    if not path.startswith(prefix):
        return ""
    database_id = unquote(path[len(prefix):]).strip()
    return database_id if DATABASE_ID_PATTERN.fullmatch(database_id) else ""


def backup_dir_for_database(db: Path) -> Path:
    return db.parent / "ServerBackups"


def create_backup(settings: Dict[str, Any], db: Path, force: bool) -> Dict[str, Any]:
    if not db.exists():
        return {"Name": "", "Length": 0, "CreatedUnixMs": 0, "Revision": ""}

    out_dir = backup_dir_for_database(db)
    make_private_dir(out_dir)
    stamp = time.strftime("%Y%m%d-%H%M%S", time.localtime())
    name = f"clipman-history-{stamp}-{time.time_ns() % 1_000_000_000:09d}.clipdb"
    target = out_dir / name
    if not force:
        newest = newest_backup(out_dir)
        interval = int(settings["BackupIntervalMinutes"])
        if newest is not None and interval > 0 and time.time() - newest.stat().st_mtime < interval * 60:
            return backup_info(newest)
    shutil.copyfile(db, target)
    make_private_file(target)
    prune_backup_directory(settings, out_dir)
    return backup_info(target)


def newest_backup(out_dir: Path) -> Path | None:
    backups = sorted(out_dir.glob("*.clipdb"), key=lambda p: p.stat().st_mtime, reverse=True)
    return backups[0] if backups else None


def backup_info(path: Path) -> Dict[str, Any]:
    return {
        "Name": path.name,
        "Length": path.stat().st_size if path.exists() else 0,
        "CreatedUnixMs": modified_ms(path),
        "Revision": revision(path),
    }


def prune_backup_directory(
    settings: Dict[str, Any],
    out_dir: Path,
    *,
    cutoff: float | None = None,
    max_backups: int | None = None,
) -> int:
    if cutoff is None:
        retention = int(settings["BackupRetentionHours"])
        cutoff = time.time() - retention * 3600
    if max_backups is None:
        max_backups = int(settings["MaxBackups"])

    backups = sorted(out_dir.glob("*.clipdb"), key=lambda p: p.stat().st_mtime, reverse=True)
    original_count = len(backups)
    for path in backups:
        if path.stat().st_mtime < cutoff:
            path.unlink(missing_ok=True)
    backups = sorted(out_dir.glob("*.clipdb"), key=lambda p: p.stat().st_mtime, reverse=True)
    for path in backups[max_backups:]:
        path.unlink(missing_ok=True)
    return original_count - len(list(out_dir.glob("*.clipdb")))


def prune_all_backup_directories(
    settings: Dict[str, Any],
    lock_for_database: Callable[[str], Any] | None = None,
) -> int:
    root = database_root(settings)
    if not root.exists():
        return 0

    removed = 0
    for bucket in root.iterdir():
        if bucket.is_symlink() or not bucket.is_dir() or not DATABASE_ID_PATTERN.fullmatch(bucket.name):
            continue
        out_dir = bucket / "ServerBackups"
        if out_dir.is_symlink() or not out_dir.is_dir():
            continue
        if lock_for_database is None:
            removed += prune_backup_directory(settings, out_dir)
            continue
        with lock_for_database(bucket.name):
            removed += prune_backup_directory(settings, out_dir)
    return removed


def start_backup_prune_thread(settings: Dict[str, Any], server: Any) -> None:
    def worker() -> None:
        while True:
            try:
                removed = prune_all_backup_directories(settings, server.database_lock)
                if removed:
                    logging.info("Removed %s expired Paxclip Server backup(s).", removed)
            except Exception:
                logging.exception("Backup retention pass failed.")
            time.sleep(BACKUP_PRUNE_INTERVAL_SECONDS)

    Thread(target=worker, daemon=True).start()


def list_database_infos(settings: Dict[str, Any]) -> List[Dict[str, Any]]:
    root = database_root(settings)
    if not root.exists():
        return []
    results: List[Dict[str, Any]] = []
    for bucket in sorted(root.iterdir(), key=lambda p: p.name.lower()):
        if not bucket.is_dir():
            continue
        db = bucket / "clipvault-history.clipdb"
        metadata = load_database_metadata(db)
        backups = list((bucket / "ServerBackups").glob("*.clipdb")) if (bucket / "ServerBackups").exists() else []
        modified = modified_ms(db) if db.exists() else 0
        last_seen = int(metadata.get("LastSeenUnixMs", 0) or 0)
        last_written = int(metadata.get("LastWrittenUnixMs", 0) or 0)
        first_seen = int(metadata.get("FirstSeenUnixMs", 0) or 0)
        results.append({
            "DatabaseId": bucket.name,
            "Length": db.stat().st_size if db.exists() else 0,
            "ModifiedUnixMs": modified,
            "FirstSeenUnixMs": first_seen,
            "LastSeenUnixMs": last_seen,
            "LastWrittenUnixMs": last_written,
            "LastActivityUnixMs": max(last_seen, last_written, modified),
            "LastEvent": str(metadata.get("LastEvent", "")),
            "BackupCount": len(backups),
            "Exists": db.exists(),
        })
    return sorted(results, key=lambda item: int(item["LastActivityUnixMs"]), reverse=True)


def format_age(timestamp_ms: int) -> str:
    if timestamp_ms <= 0:
        return L.t("unknown")
    seconds = max(0, int(time.time() - (timestamp_ms / 1000)))
    if seconds < 60:
        return L.format("%ds ago", seconds)
    minutes = seconds // 60
    if minutes < 60:
        return L.format("%dm ago", minutes)
    hours = minutes // 60
    if hours < 48:
        return L.format("%dh ago", hours)
    days = hours // 24
    return L.format("%dd ago", days)


def print_database_list(settings: Dict[str, Any], as_json: bool) -> None:
    items = list_database_infos(settings)
    if as_json:
        print(json.dumps({"Databases": items}, indent=2, sort_keys=True))
        return
    if not items:
        print(L.t("No Paxclip Server database buckets found."))
        return
    print(L.t("Database buckets:"))
    for item in items:
        database_id = str(item["DatabaseId"])
        display_id = database_id[:12] + "..." if len(database_id) > 15 else database_id
        print(L.format(
            "%s  size=%d bytes  last_seen=%s  last_written=%s  backups=%d",
            display_id, item['Length'], format_age(int(item['LastSeenUnixMs'])),
            format_age(int(item['LastWrittenUnixMs'])), item['BackupCount']
        ))
    print()
    print(L.t("Use --list-databases-json for full IDs and exact timestamps."))


def matching_stale_databases(settings: Dict[str, Any], older_than_days: int) -> List[Dict[str, Any]]:
    cutoff_ms = now_ms() - older_than_days * 24 * 60 * 60 * 1000
    return [item for item in list_database_infos(settings) if int(item["LastActivityUnixMs"]) > 0 and int(item["LastActivityUnixMs"]) < cutoff_ms]


def move_database_bucket_to_deleted(settings: Dict[str, Any], database_id: str) -> Path:
    source = database_bucket_path(settings, database_id)
    if not source.exists() or not source.is_dir():
        raise SystemExit(L.format("Database bucket not found: %s", database_id))
    target_root = deleted_database_root(settings)
    make_private_dir(target_root)
    stamp = time.strftime("%Y%m%d-%H%M%S", time.localtime())
    target = target_root / f"{database_id}-{stamp}"
    counter = 1
    while target.exists():
        counter += 1
        target = target_root / f"{database_id}-{stamp}-{counter}"
    shutil.move(str(source), str(target))
    return target


def database_info_by_id(settings: Dict[str, Any], database_id: str) -> Dict[str, Any] | None:
    for item in list_database_infos(settings):
        if str(item["DatabaseId"]) == database_id:
            return item
    return None


def ensure_database_is_not_recent(settings: Dict[str, Any], database_id: str, force_recent: bool) -> None:
    if force_recent:
        return
    item = database_info_by_id(settings, database_id)
    if item is None:
        return
    last_activity = int(item["LastActivityUnixMs"])
    if last_activity <= 0:
        return
    age_ms = now_ms() - last_activity
    if age_ms < 24 * 60 * 60 * 1000:
        raise SystemExit(L.format(
            "Refusing to move recently active database bucket %s. "
            "Last activity was %s. "
            "Wait 24 hours or add --force-recent if you are certain this is the right bucket.",
            database_id, format_age(last_activity)
        ))


def delete_database_bucket(settings: Dict[str, Any], database_id: str, confirm: bool, force_recent: bool) -> int:
    if not confirm:
        raise SystemExit(L.t("Refusing to move a database bucket without --confirm. This is intentionally not automatic."))
    ensure_database_is_not_recent(settings, database_id, force_recent)
    target = move_database_bucket_to_deleted(settings, database_id)
    print(L.format("Moved database bucket to %s", target))
    return 0


def prune_database_buckets(settings: Dict[str, Any], older_than_days: int, confirm: bool) -> int:
    if older_than_days <= 0:
        raise SystemExit(L.t("--prune-databases-days must be greater than zero."))
    matches = matching_stale_databases(settings, older_than_days)
    if not matches:
        print(L.format("No database buckets older than %d days.", older_than_days))
        return 0
    if not confirm:
        print(L.format("Database buckets older than %d days that would be moved:", older_than_days))
        for item in matches:
            print(L.format("  %s  size=%d bytes  last_activity=%s", item['DatabaseId'], item['Length'], format_age(int(item['LastActivityUnixMs']))))
        print()
        print(L.t("Nothing was changed. Add --confirm to move these buckets to DeletedDatabases."))
        return 0
    for item in matches:
        target = move_database_bucket_to_deleted(settings, str(item["DatabaseId"]))
        print(L.format("Moved %s to %s", item['DatabaseId'], target))
    return 0


def run_configured_database_prune(settings: Dict[str, Any]) -> None:
    older_than_days = int(settings.get("DatabasePruneDays", 0) or 0)
    if older_than_days <= 0:
        return
    matches = matching_stale_databases(settings, older_than_days)
    if not matches:
        logging.info("No database buckets older than %s days.", older_than_days)
        return
    for item in matches:
        database_id = str(item["DatabaseId"])
        target = move_database_bucket_to_deleted(settings, database_id)
        logging.info(
            "Moved stale database bucket %s to %s after %s days without activity.",
            database_id,
            target,
            older_than_days,
        )


def start_database_prune_thread(settings: Dict[str, Any]) -> None:
    older_than_days = int(settings.get("DatabasePruneDays", 0) or 0)
    if older_than_days <= 0:
        return
    interval_hours = max(1, int(settings.get("DatabasePruneIntervalHours", 24) or 24))

    def worker() -> None:
        while True:
            try:
                run_configured_database_prune(settings)
            except Exception:
                logging.exception("Configured database prune pass failed.")
            time.sleep(interval_hours * 60 * 60)

    Thread(target=worker, daemon=True).start()


def setup_page_html(code: str, state: Dict[str, Any], user_agent: str, accept_language: str = "") -> bytes:
    language = L.resolve_accept_language(accept_language)
    agent = user_agent.lower()
    if "iphone" in agent or "ipad" in agent:
        suggestion = L.t("On this iPhone or iPad, download the connection file and choose Paxclip when iOS asks how to open it.", language)
    elif "android" in agent:
        suggestion = L.t("On this Android device, download the connection file and open it with Paxclip.", language)
    elif "macintosh" in agent or "mac os" in agent:
        suggestion = L.t("On this Mac, download the connection file, then import it from Paxclip Settings.", language)
    elif "windows" in agent:
        suggestion = L.t("On this Windows computer, download the connection file, then import it from Paxclip Preferences.", language)
    elif "linux" in agent:
        suggestion = L.t("On this Linux computer, download the connection file, then import it from Paxclip Settings.", language)
    else:
        suggestion = L.t("Download the connection file on the device where you want to configure Paxclip.", language)
    expires = datetime.fromtimestamp(int(state["expires_unix_ms"]) / 1000, tz=timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    download_path = "/setup/" + code + "/connection.clpconf"
    title = html.escape(L.t("Connect Paxclip to this server", language))
    document = f"""<!doctype html>
<html lang="{language}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{title}</title>
  <style>
    body {{ margin: 0; font: 1rem/1.55 system-ui, sans-serif; color: #181818; background: #fff; }}
    main {{ max-width: 44rem; margin: 0 auto; padding: 1.25rem; }}
    h1, h2 {{ line-height: 1.2; }}
    .download {{ display: inline-block; padding: .75rem 1rem; border: 2px solid #174ea6; color: #fff; background: #174ea6; font-weight: 700; text-decoration: none; }}
    .download:focus, a:focus {{ outline: 3px solid #d9480f; outline-offset: 3px; }}
    .notice {{ border-left: .3rem solid #d9480f; padding-left: 1rem; }}
  </style>
</head>
<body>
<main>
  <h1>{title}</h1>
  <p>{html.escape(suggestion)}</p>
  <p><a class="download" href="{html.escape(download_path, quote=True)}" download>{html.escape(L.t("Download Paxclip server connection", language))}</a></p>
  <p class="notice"><strong>{html.escape(L.t("Keep the downloaded file private.", language))}</strong> {html.escape(L.t("It contains the server token. It does not contain your clipboard history password.", language))}</p>
  <p>{html.escape(L.format("This temporary page expires at %s or after %d more connection-file downloads.", expires, int(state['remaining_downloads']), language=language))}</p>
  <h2>{html.escape(L.t("Finish setup in Paxclip", language))}</h2>
  <ol>
    <li>{L.t("Open the downloaded <code>.clpconf</code> file with Paxclip, or use <strong>Import server connection file</strong> in Paxclip Settings or Preferences.", language)}</li>
    <li>{html.escape(L.t("Review the server address.", language))}</li>
    <li>{html.escape(L.t("Enter your history password. The server never receives or stores it.", language))}</li>
    <li>{html.escape(L.t("Save the settings and confirm that history loads.", language))}</li>
    <li>{html.escape(L.t("Delete the downloaded connection file when setup is complete.", language))}</li>
  </ol>
  <h2>{html.escape(L.t("Get Paxclip", language))}</h2>
  <ul>
    <li><a href="https://github.com/OnjLouis/Clipman/releases/latest">{html.escape(L.t("Windows, macOS, Linux and Android downloads", language))}</a></li>
    <li><a href="https://apps.apple.com/app/clipman/id6793250105">{html.escape(L.t("Paxclip for iPhone and iPad on the App Store", language))}</a></li>
  </ul>
  <p>{html.escape(L.t("This page does not inspect your device, load external resources or send analytics. Its platform suggestion uses only the browser identification sent with this request.", language))}</p>
</main>
</body>
</html>
"""
    return document.encode("utf-8")


class ThreadingServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    request_queue_size = 64

    def finish_request(self, request: Any, client_address: Any) -> None:
        try:
            request.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        except OSError:
            pass
        if isinstance(request, ssl.SSLSocket):
            request.settimeout(TLS_HANDSHAKE_TIMEOUT_SECONDS)
            try:
                request.do_handshake()
            except (ssl.SSLError, OSError) as error:
                logging.debug("TLS handshake ended before an HTTP request: %s", type(error).__name__)
                return
        super().finish_request(request, client_address)

    def __init__(self, server_address: Tuple[str, int], request_handler_class: Any):
        super().__init__(server_address, request_handler_class)
        self.started_unix_ms = now_ms()
        self._stats_lock = Lock()
        self._database_locks_lock = Lock()
        self.setup_link_lock = Lock()
        self.relay_lock = Lock()
        self.web_transfer_slots = BoundedSemaphore(4)
        self._database_locks: Dict[str, Any] = {}
        self._stats: Dict[str, Any] = {
            "Requests": 0,
            "DatabaseUploads": 0,
            "DatabaseDownloads": 0,
            "DatabasePolls": 0,
            "HealthChecks": 0,
            "Conflicts": 0,
            "BytesReceived": 0,
            "BytesSent": 0,
            "Methods": {},
            "StatusCodes": {},
            "Clients": {},
        }

    def database_lock(self, database_id: str) -> Any:
        with self._database_locks_lock:
            lock = self._database_locks.get(database_id)
            if lock is None:
                lock = Lock()
                self._database_locks[database_id] = lock
            return lock

    def record_request(self, client_ip: str, method: str, path: str, status_code: int, bytes_received: int = 0, bytes_sent: int = 0) -> None:
        with self._stats_lock:
            self._stats["Requests"] += 1
            methods = self._stats["Methods"]
            methods[method] = int(methods.get(method, 0)) + 1
            if path == "/api/v1/health":
                self._stats["HealthChecks"] += 1
            elif path.startswith("/api/v1/database/"):
                if method == "PUT":
                    self._stats["DatabaseUploads"] += 1
                elif method == "GET":
                    self._stats["DatabaseDownloads"] += 1
                elif method == "HEAD":
                    self._stats["DatabasePolls"] += 1
            if status_code in (409, 412):
                self._stats["Conflicts"] += 1
            self._stats["BytesReceived"] += max(0, bytes_received)
            self._stats["BytesSent"] += max(0, bytes_sent)
            status_codes = self._stats["StatusCodes"]
            key = str(status_code)
            status_codes[key] = int(status_codes.get(key, 0)) + 1
            clients = self._stats["Clients"]
            clients[client_ip] = int(clients.get(client_ip, 0)) + 1

    def runtime_summary(self) -> Dict[str, Any]:
        with self._stats_lock:
            uptime_ms = now_ms() - int(self.started_unix_ms)
            clients = dict(self._stats["Clients"])
            return {
                "StartedUnixMs": int(self.started_unix_ms),
                "UptimeSeconds": int(uptime_ms / 1000),
                "Requests": int(self._stats["Requests"]),
                "DatabaseUploads": int(self._stats["DatabaseUploads"]),
                "DatabaseDownloads": int(self._stats["DatabaseDownloads"]),
                "DatabasePolls": int(self._stats["DatabasePolls"]),
                "HealthChecks": int(self._stats["HealthChecks"]),
                "Conflicts": int(self._stats["Conflicts"]),
                "BytesReceived": int(self._stats["BytesReceived"]),
                "BytesSent": int(self._stats["BytesSent"]),
                "UniqueClients": len(clients),
                "Methods": dict(self._stats["Methods"]),
                "StatusCodes": dict(self._stats["StatusCodes"]),
            }

    def log_runtime_summary(self, reason: str) -> None:
        summary = self.runtime_summary()
        logging.info(
            "Paxclip Server runtime summary (%s): uptime=%ss requests=%s database_uploads=%s database_downloads=%s database_polls=%s conflicts=%s "
            "unique_clients=%s bytes_received=%s bytes_sent=%s status_codes=%s",
            reason,
            summary["UptimeSeconds"],
            summary["Requests"],
            summary["DatabaseUploads"],
            summary["DatabaseDownloads"],
            summary["DatabasePolls"],
            summary["Conflicts"],
            summary["UniqueClients"],
            summary["BytesReceived"],
            summary["BytesSent"],
            summary["StatusCodes"],
        )


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "ClipmanServerLinux/" + APP_VERSION
    protocol_version = "HTTP/1.1"
    timeout = CLIENT_SOCKET_TIMEOUT_SECONDS

    def do_GET(self) -> None:
        self.route()

    def do_HEAD(self) -> None:
        self.route()

    def do_POST(self) -> None:
        self.route()

    def do_PUT(self) -> None:
        self.route()

    def do_DELETE(self) -> None:
        self.route()

    def log_message(self, fmt: str, *args: Any) -> None:
        message = fmt % args
        if '"HEAD /api/v1/database/' in message and ' 200 ' in message:
            return
        message = DATABASE_LOG_PATTERN.sub(r"\1<database-id>", message)
        message = SETUP_LOG_PATTERN.sub(r"\1<temporary-code>", message)
        logging.info("%s - %s", self.address_string(), message)

    @property
    def settings(self) -> Dict[str, Any]:
        return self.server.settings  # type: ignore[attr-defined]

    def route(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"
        if path == "/web" or path.startswith("/web/"):
            self.serve_web(parsed)
            return
        if path == "/" and self.command in {"GET", "HEAD"}:
            self.send_setup_response(200, b"Paxclip Server is running.\n", "text/plain; charset=utf-8")
            return
        setup_match = SETUP_PATH_PATTERN.fullmatch(path)
        if setup_match and self.command in {"GET", "HEAD"}:
            self.serve_setup(setup_match.group(1), bool(setup_match.group(2)))
            return
        if path.startswith("/setup/"):
            self.send_setup_response(404, b"This temporary Paxclip setup link is unavailable.\n", "text/plain; charset=utf-8")
            return
        if self.command == "GET" and path == "/api/v1/health":
            self.write_json(status(self.settings, self.server))
            return

        if self.headers.get("X-Paxclip-Web") is not None:
            if (self.settings.get("WebClientEnabled") is not True
                    or self.headers.get("X-Paxclip-Web") != "1"
                    or not self.web_request_allowed()
                    or not database_id_from_path(path)
                    or parsed.query or parsed.params
                    or self.command not in {"GET", "HEAD", "PUT"}):
                self.send_web_response(403, b"Browser access is unavailable.\n", "text/plain")
                return
            if self.command == "PUT" and (self.headers.get("Origin") != client_server_address(self.settings)
                    or (not self.headers.get("If-Match") and self.headers.get("If-None-Match") != "*")):
                self.send_web_response(400, b"Conditional browser upload required.\n", "text/plain")
                return

        if not self.authorized():
            self.send_text(401, "Unauthorized")
            return

        if self.relay_route(path, parse_qs(parsed.query)):
            return

        database_id = database_id_from_path(path)
        if database_id and self.command == "HEAD":
            self.head_database(database_id)
        elif database_id and self.command == "GET":
            self.download_database(database_id)
        elif database_id and self.command == "PUT":
            self.upload_database(database_id)
        elif path == "/api/v1/backup" and self.command == "POST":
            self.send_text(404, "Use a database-scoped backup endpoint")
        elif path == "/api/v1/backups" and self.command == "GET":
            self.write_json({"Backups": self.list_backups()})
        elif path == "/api/v1/restore" and self.command == "POST":
            self.restore_backup(parse_qs(parsed.query).get("name", [""])[0])
        else:
            self.send_text(404, "Not found")

    def serve_setup(self, code: str, download: bool) -> None:
        config_path = self.server.config_path  # type: ignore[attr-defined]
        with self.server.setup_link_lock:  # type: ignore[attr-defined]
            state = load_valid_setup_state(config_path, code)
            if state is None:
                self.send_setup_response(404, b"This temporary Paxclip setup link is unavailable.\n", "text/plain; charset=utf-8")
                return
            if download and self.command == "GET":
                state = consume_setup_download(config_path, code)
                if state is None:
                    self.send_setup_response(404, b"This temporary Paxclip setup link is unavailable.\n", "text/plain; charset=utf-8")
                    return

        if download:
            data = connection_config_bytes(self.settings)
            self.send_setup_response(
                200,
                data,
                "application/x-clipvault-server-connection",
                'attachment; filename="clipvault-server-connection.clpconf"',
            )
            return
        self.send_setup_response(200, setup_page_html(code, state, self.headers.get("User-Agent", ""), self.headers.get("Accept-Language", "")), "text/html; charset=utf-8")

    def send_setup_response(self, status_code: int, data: bytes, content_type: str, disposition: str = "") -> None:
        self.send_response(status_code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store, max-age=0")
        self.send_header("Pragma", "no-cache")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
        if disposition:
            self.send_header("Content-Disposition", disposition)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)
        self.record(status_code, bytes_sent=0 if self.command == "HEAD" else len(data))

    def authorized(self) -> bool:
        token = str(self.settings.get("AuthToken", "")).strip()
        return bool(token) and hmac.compare_digest(
            self.headers.get("Authorization", "").strip().encode("utf-8"),
            ("Bearer " + token).encode("utf-8"),
        )

    def serve_web(self, parsed: Any) -> None:
        # Never expose connection files or tokens through the browser host.
        if self.settings.get("WebClientEnabled") is not True:
            self.send_web_response(404, b"Browser access is disabled.\n", "text/plain")
            return
        name = parsed.path.removeprefix("/web/") if parsed.path.startswith("/web/") else ""
        if parsed.query or parsed.params or name not in {"", "preview.json", *WEB_ASSETS}:
            self.send_web_response(404, b"Not found.\n", "text/plain")
            return
        address = client_server_address(self.settings)
        if not self.web_request_allowed(navigation=name == ""):
            self.send_web_response(403, b"HTTPS and the configured browser origin are required.\n", "text/plain")
            return
        if self.command not in {"GET", "HEAD"}:
            self.send_web_response(405, b"Read-only browser assets.\n", "text/plain")
            return
        if parsed.path == "/web":
            self.send_web_response(308, b"", "text/plain", location="/web/")
            return
        if name == "preview.json":
            self.send_web_response(200, json.dumps({"server": address, "direct": True}).encode(), "application/json")
            return
        name = name or "index.html"
        if not self.server.web_transfer_slots.acquire(blocking=False):
            self.send_web_response(503, b"Browser host is busy; retry shortly.\n", "text/plain")
            return
        try:
            source, size = open_web_asset(name)
            with source:
                self.web_headers(200, size, WEB_ASSETS[name])
                if self.command != "HEAD":
                    remaining = size
                    while remaining:
                        chunk = source.read(min(remaining, 64 * 1024))
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        remaining -= len(chunk)
                self.record(200, bytes_sent=0 if self.command == "HEAD" else size)
        except (OSError, ValueError):
            self.close_connection = True
        finally:
            self.server.web_transfer_slots.release()

    def web_request_allowed(self, navigation: bool = False) -> bool:
        address = client_server_address(self.settings)
        origin = urlparse(address)
        direct_tls = isinstance(self.connection, ssl.SSLSocket)
        proxy_tls = (self.client_address[0] in self.settings.get("WebProxyAddresses", [])
                     and self.headers.get("X-Forwarded-Proto") == "https")
        cross_site = (self.headers.get("Sec-Fetch-Site") == "cross-site"
                      and not (navigation and self.headers.get("Sec-Fetch-Dest") == "document"))
        return (origin.scheme == "https" and (direct_tls or proxy_tls)
                and self.headers.get("Host") == origin.netloc
                and self.headers.get("Origin", address) == address and not cross_site)

    def web_headers(self, code: int, length: int, content_type: str, location: str = "") -> None:
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(length))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", WEB_CSP)
        self.send_header("Permissions-Policy", "camera=(), microphone=(), geolocation=()")
        if location:
            self.send_header("Location", location)
        self.send_header("Connection", "close")
        self.close_connection = True
        self.end_headers()

    def send_web_response(self, code: int, data: bytes, content_type: str, location: str = "") -> None:
        self.web_headers(code, len(data), content_type, location)
        if self.command != "HEAD":
            self.wfile.write(data)
        self.record(code, bytes_sent=0 if self.command == "HEAD" else len(data))

    def head_database(self, database_id: str) -> None:
        with self.server.database_lock(database_id):  # type: ignore[attr-defined]
            db = database_path(self.settings, database_id)
            if not db.exists():
                self.send_response(404)
                self.end_headers()
                self.record(404)
                return
            touch_database(self.settings, database_id, "head")
            rev = revision(db)
            length = db.stat().st_size
        self.send_response(200)
        self.send_header("ETag", f'"{rev}"')
        self.send_header("X-Clipman-Revision", rev)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(length))
        self.end_headers()
        self.record(200)

    def download_database(self, database_id: str) -> None:
        with self.server.database_lock(database_id):  # type: ignore[attr-defined]
            db = database_path(self.settings, database_id)
            if not db.exists():
                self.send_text(404, "Database not found")
                return
            touch_database(self.settings, database_id, "download")
            rev = revision(db)
            data = db.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("ETag", f'"{rev}"')
        self.send_header("X-Clipman-Revision", rev)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        self.record(200, bytes_sent=len(data))

    def upload_database(self, database_id: str) -> None:
        raw_length = self.headers.get("Content-Length", "").strip()
        try:
            length = int(raw_length)
        except ValueError:
            self.send_text(400, "A valid Content-Length header is required")
            return
        max_database_bytes = max(1, int(self.settings.get("MaxDatabaseBytes", 64 * 1024 * 1024)))
        if length < 0:
            self.send_text(400, "Content-Length cannot be negative")
            return
        if length > max_database_bytes:
            self.send_text(413, f"Database exceeds the configured {max_database_bytes} byte limit")
            return

        data = self.rfile.read(length)
        if len(data) != length:
            self.send_text(400, "Request body ended before Content-Length bytes were received")
            return

        if self.headers.get("X-Paxclip-Web") == "1" and not data.startswith(b"CLIPDB2"):
            self.send_web_response(400, b"Encrypted browser upload required.\n", "text/plain")
            return

        expected = self.headers.get("If-Match", "").strip().strip('"')
        create_only = self.headers.get("If-None-Match", "").strip()
        if create_only and create_only != "*":
            self.send_text(400, "If-None-Match must be * when creating a database")
            return
        if expected and create_only:
            self.send_text(400, "If-Match and If-None-Match cannot be used together")
            return
        with self.server.database_lock(database_id):  # type: ignore[attr-defined]
            db = database_path(self.settings, database_id)
            current = revision(db)
            if create_only == "*" and db.exists():
                payload = b"Database already exists"
                self.send_response(412)
                self.send_header("X-Clipman-Revision", current)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                self.record(412, bytes_received=len(data), bytes_sent=len(payload))
                return
            if expected and expected != current:
                payload = b"Database revision changed"
                self.send_response(409)
                self.send_header("X-Clipman-Revision", current)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                self.record(409, bytes_received=len(data), bytes_sent=len(payload))
                return

            if db.exists() and db.read_bytes() == data:
                touch_database(self.settings, database_id, "head")
                new_revision = current
            else:
                if self.settings.get("CreateBackupBeforeEveryUpload", True):
                    create_backup(self.settings, db, False)
                make_private_dir(db.parent)
                tmp = db.with_suffix(db.suffix + ".upload.tmp")
                tmp.write_bytes(data)
                make_private_file(tmp)
                tmp.replace(db)
                make_private_file(db)
                touch_database(self.settings, database_id, "write")
                new_revision = revision(db)

        payload = json.dumps(status(self.settings, self.server), indent=2, sort_keys=True).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("X-Clipman-Revision", new_revision)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
        self.record(200, bytes_received=len(data), bytes_sent=len(payload))

    def list_backups(self) -> List[Dict[str, Any]]:
        out_dir = Path(self.settings["DatabasePath"]).parent / "Databases"
        if not out_dir.exists():
            return []
        return [backup_info(p) for p in sorted(out_dir.glob("*/ServerBackups/*.clipdb"), key=lambda p: p.stat().st_mtime, reverse=True)]

    def restore_backup(self, name: str) -> None:
        self.send_text(404, "Use a database-scoped restore endpoint")

# ---- Paxclip relay (file-transfer/3 envelopes) -------------------------------------------
    #
    # The server is a blind store: it never sees a file name, a key or a byte of plaintext. It only
    # checks identifiers, quotas and the TTL, then hands opaque base64/binary blobs between devices
    # that already trust each other (ADR-0002, ADR-0005, ADR-0007).

    def relay_unavailable(self) -> None:
        self.send_text(404, "Paxclip relay is disabled on this server")

    def read_json_body(self, max_bytes: int) -> Optional[Dict[str, Any]]:
        raw_length = self.headers.get("Content-Length", "").strip()
        try:
            length = int(raw_length)
        except ValueError:
            self.send_text(411, "A valid Content-Length header is required")
            return None
        if length < 0:
            self.send_text(400, "Content-Length cannot be negative")
            return None
        if length > max_bytes:
            self.send_text(413, f"Relay request exceeds the configured {max_bytes} byte limit")
            return None
        data = self.rfile.read(length)
        if len(data) != length:
            self.send_text(400, "Request body ended before Content-Length bytes were received")
            return None
        try:
            value = json.loads(data.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            self.send_text(400, "Relay request body must be JSON")
            return None
        if not isinstance(value, dict):
            self.send_text(400, "Relay request body must be a JSON object")
            return None
        return value

    def relay_write_error(self, status_code: int, reason: str) -> None:
        data = json.dumps({"Error": reason}, indent=2, sort_keys=True).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)
        self.record(status_code, bytes_sent=0 if self.command == "HEAD" else len(data))

    def relay_write_json(self, value: Dict[str, Any], status_code: int = 200) -> None:
        data = json.dumps(value, indent=2, sort_keys=True).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)
        self.record(status_code, bytes_sent=0 if self.command != "HEAD" else 0)

    def relay_route(self, path: str, query: Dict[str, List[str]]) -> bool:
        if not path.startswith("/api/v2/relay"):
            return False
        if not relay_enabled(self.settings):
            self.relay_unavailable()
            return True
        try:
            relay_maybe_sweep(self.settings)
        except OSError as error:
            logging.warning("Relay maintenance failed: %s", type(error).__name__)
        try:
            if path == "/api/v2/relay/envelopes" and self.command == "POST":
                self.relay_post_envelope()
                return True
            if path == "/api/v2/relay/events" and self.command == "GET":
                self.relay_get_events(query)
                return True
            if path == "/api/v2/relay/pairing" and self.command == "POST":
                self.relay_create_pairing()
                return True
            pairing_match = RELAY_PAIRING_PATH_PATTERN.fullmatch(path)
            if pairing_match and self.command in {"GET", "POST"}:
                self.relay_pairing(pairing_match.group(1))
                return True
            transfer_match = RELAY_TRANSFER_PATH_PATTERN.fullmatch(path)
            if transfer_match and self.command in {"GET", "DELETE"}:
                self.relay_transfer(transfer_match.group(1))
                return True
            chunk_match = RELAY_CHUNK_PATH_PATTERN.fullmatch(path)
            if chunk_match and self.command in {"GET", "PUT", "HEAD"}:
                self.relay_chunk(chunk_match.group(1), chunk_match.group(2), chunk_match.group(3))
                return True
            pull_match = RELAY_TRANSFER_ACTION_PATTERN.fullmatch(path)
            if pull_match and self.command == "POST" and pull_match.group(2) in {"pull", "ack"}:
                self.relay_transfer_action(pull_match.group(1), pull_match.group(2))
                return True
        except ValueError as error:
            self.relay_write_error(400, str(error))
            return True
        self.relay_write_error(404, "This relay endpoint does not exist")
        return True

    def relay_post_envelope(self) -> None:
        limits = relay_limits(self.settings)
        body = self.read_json_body(limits["MaxEnvelopeBytes"])
        if body is None:
            return
        transfer_id = validated_relay_transfer_id(str(body.get("transfer_id", "")))
        sender = validated_relay_device_id(str(body.get("sender_device_id", "")))
        targets_raw = body.get("target_device_ids")
        if not isinstance(targets_raw, list) or not targets_raw:
            raise ValueError("target_device_ids must be a non-empty list.")
        if len(targets_raw) > RELAY_MAX_DEVICES_PER_ENVELOPE:
            raise ValueError("target_device_ids has too many devices.")
        targets = [validated_relay_device_id(str(item)) for item in targets_raw]
        if sender in targets:
            raise ValueError("A device cannot relay a transfer to itself.")
        recipients_raw = body.get("recipients")
        if not isinstance(recipients_raw, list) or not recipients_raw:
            raise ValueError("recipients must be a non-empty list.")
        recipients: List[Dict[str, str]] = []
        seen: Set[str] = set()
        for item in recipients_raw:
            if not isinstance(item, dict):
                raise ValueError("every recipient must be an object.")
            device = validated_relay_device_id(str(item.get("device_id", "")))
            if device in seen or device not in targets:
                raise ValueError("recipients must list each target device exactly once.")
            seen.add(device)
            recipients.append({
                "device_id": device,
                "wrapped_cek_b64": validated_relay_base64(item.get("wrapped_cek_b64", ""), "wrapped_cek_b64", 1024),
                "ephemeral_pub_b64": validated_relay_base64(item.get("ephemeral_pub_b64", ""), "ephemeral_pub_b64", 256),
            })
        if seen != set(targets):
            raise ValueError("recipients must cover every target device.")
        encrypted_meta = validated_relay_base64(body.get("encrypted_meta_b64", ""), "encrypted_meta_b64", 48 * 1024)
        mode = str(body.get("mode", ""))
        if mode not in RELAY_RELAY_TRANSFER_MODES:
            raise ValueError("mode must be auto_cache, on_demand or manual.")
        try:
            total_bytes = int(body.get("total_bytes", 0))
        except (TypeError, ValueError):
            raise ValueError("total_bytes must be a whole number.") from None
        if total_bytes <= 0 or total_bytes > limits["MaxTotalBytes"]:
            raise ValueError("total_bytes is outside the relay quota.")
        ttl_hours = relay_clamped_ttl(body.get("ttl_hours", limits["DefaultTtlHours"]))

        with self.server.relay_lock:  # type: ignore[attr-defined]
            existing = relay_load_state(self.settings, transfer_id)
            if existing:
                if str(existing.get("SenderDeviceId", "")) != sender:
                    self.relay_write_error(409, "transfer_id already belongs to another sender")
                    return
                self.relay_write_json({
                    "TransferId": transfer_id,
                    "ExpiresUnixMs": int(existing.get("ExpiresUnixMs", 0)),
                    "Cursor": int(existing.get("Cursor", 0)),
                    "MaxChunkBytes": limits["MaxChunkBytes"],
                    "AlreadyCreated": True,
                })
                return
            if str(body.get("clip_id", transfer_id)) != transfer_id:
                raise ValueError("clip_id must equal transfer_id.")
            envelope = {
                "transfer_id": transfer_id,
                "sender_device_id": sender,
                "target_device_ids": targets,
                "recipients": recipients,
                "encrypted_meta_b64": encrypted_meta,
                "mode": mode,
                "total_bytes": total_bytes,
                "ttl_hours": ttl_hours,
            }
            path = relay_envelope_path(self.settings, transfer_id)
            make_private_dir(path.parent)
            payload = json.dumps(envelope, indent=2, sort_keys=True).encode("utf-8")
            tmp = path.with_suffix(path.suffix + ".tmp")
            tmp.write_bytes(payload)
            make_private_file(tmp)
            tmp.replace(path)
            make_private_file(path)
            created = now_ms()
            state = {
                "TransferId": transfer_id,
                "SenderDeviceId": sender,
                "TargetDeviceIds": targets,
                "Mode": mode,
                "TotalBytes": total_bytes,
                "CreatedUnixMs": created,
                "ExpiresUnixMs": created + ttl_hours * 3600 * 1000,
                "Acks": {},
                "PullRequests": [],
                "Cursor": 0,
            }
            cursor = relay_append_event(self.settings, {
                "Kind": "envelope",
                "TransferId": transfer_id,
                "SenderDeviceId": sender,
                "Recipients": targets,
                "EnvelopeB64": encrypted_meta,
            })
            state["Cursor"] = cursor
            relay_save_state(self.settings, transfer_id, state)
            used = relay_usage_bytes(self.settings)
            if used > limits["MaxTotalBytes"]:
                relay_sweep_transfers(self.settings)
        self.relay_write_json({
            "TransferId": transfer_id,
            "ExpiresUnixMs": state["ExpiresUnixMs"],
            "Cursor": cursor,
            "MaxChunkBytes": limits["MaxChunkBytes"],
            "AlreadyCreated": False,
        })

    def relay_get_events(self, query: Dict[str, List[str]]) -> None:
        limits = relay_limits(self.settings)
        device = validated_relay_device_id(relay_query_value(query, "device_id"))
        try:
            since = int(relay_query_value(query, "since") or "0")
        except ValueError:
            raise ValueError("since must be a whole number.") from None
        try:
            wait = int(relay_query_value(query, "wait") or "0")
        except ValueError:
            raise ValueError("wait must be a whole number.") from None
        wait = max(0, min(wait, limits["EventsWaitMaxSeconds"]))
        with self.server.relay_lock:  # type: ignore[attr-defined]
            cursor = relay_load_index(self.settings)
        start = max(since, int(cursor.get("Cursor", 0)) - 5000, 0)
        cursor_value, events = relay_wait_for_events(self.settings, device, start, wait)
        out = []
        for event in events:
            entry = {key: value for key, value in event.items() if key != "Recipients"}
            out.append(entry)
        self.relay_write_json({"Cursor": cursor_value, "Events": out})

    def relay_transfer(self, transfer_id: str) -> None:
        transfer_id = validated_relay_transfer_id(transfer_id)
        state = relay_load_state(self.settings, transfer_id)
        if not state:
            self.relay_write_error(404, "Unknown relay transfer")
            return
        if self.command == "DELETE":
            device = validated_relay_device_id(self.headers.get("X-Paxclip-Device", ""))
            if device != str(state.get("SenderDeviceId", "")):
                self.relay_write_error(403, "Only the sender can cancel this transfer")
                return
            with self.server.relay_lock:  # type: ignore[attr-defined]
                relay_purge_transfer(self.settings, transfer_id)
                recipients = [str(state.get("SenderDeviceId", ""))] + [str(item) for item in state.get("TargetDeviceIds") or []]
                relay_append_event(self.settings, {
                    "Kind": "cleared",
                    "TransferId": transfer_id,
                    "SenderDeviceId": str(state.get("SenderDeviceId", "")),
                    "Recipients": [item for item in recipients if item],
                    "Reason": "cancelled",
                })
            self.relay_write_json({"TransferId": transfer_id, "Cleared": True})
            return
        envelope_path = relay_envelope_path(self.settings, transfer_id)
        envelope: Dict[str, Any] = {}
        if envelope_path.exists():
            try:
                envelope = json.loads(envelope_path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                envelope = {}
        self.relay_write_json({
            "TransferId": transfer_id,
            "SenderDeviceId": str(state.get("SenderDeviceId", "")),
            "TargetDeviceIds": list(state.get("TargetDeviceIds") or []),
            "Mode": str(state.get("Mode", "")),
            "TotalBytes": int(state.get("TotalBytes", 0)),
            "CreatedUnixMs": int(state.get("CreatedUnixMs", 0)),
            "ExpiresUnixMs": int(state.get("ExpiresUnixMs", 0)),
            "Acks": dict(state.get("Acks") or {}),
            "Envelope": envelope,
        })

    def relay_chunk(self, transfer_id: str, entry_text: str, index_text: str) -> None:
        transfer_id = validated_relay_transfer_id(transfer_id)
        entry_index = validated_relay_chunk_index(entry_text)
        chunk_index = validated_relay_chunk_index(index_text)
        limits = relay_limits(self.settings)
        state = relay_load_state(self.settings, transfer_id)
        if not state:
            self.relay_write_error(404, "Unknown relay transfer")
            return
        sender = str(state.get("SenderDeviceId", ""))
        targets = [str(item) for item in state.get("TargetDeviceIds") or []]
        path = relay_chunk_path(self.settings, transfer_id, entry_index, chunk_index)
        if self.command in {"GET", "HEAD"}:
            device = validated_relay_device_id(relay_query_value(parse_qs(urlparse(self.path).query), "device_id"))
            if device not in targets and device != sender:
                self.relay_write_error(403, "This device cannot read this transfer")
                return
            if not path.exists():
                self.relay_write_error(404, "Unknown relay chunk")
                return
            length = path.stat().st_size
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(length))
            self.send_header("X-Paxclip-Relay-Chunk", f"{entry_index}/{chunk_index}")
            self.end_headers()
            sent = 0
            if self.command != "HEAD":
                with path.open("rb") as f:
                    while True:
                        block = f.read(64 * 1024)
                        if not block:
                            break
                        self.wfile.write(block)
                        sent += len(block)
            self.record(200, bytes_sent=sent)
            return
        device = validated_relay_device_id(self.headers.get("X-Paxclip-Device", ""))
        if device != sender:
            self.relay_write_error(403, "Only the sender can store chunks")
            return
        raw_length = self.headers.get("Content-Length", "").strip()
        try:
            length = int(raw_length)
        except ValueError:
            raise ValueError("A valid Content-Length header is required.") from None
        if length < 0:
            raise ValueError("Content-Length cannot be negative.")
        if length > limits["MaxChunkBytes"]:
            self.relay_write_error(413, "Chunk exceeds the configured relay chunk size")
            return
        data = self.rfile.read(length)
        if len(data) != length:
            raise ValueError("Request body ended before Content-Length bytes were received.")
        digest = hashlib.sha256(data).hexdigest()
        with self.server.relay_lock:  # type: ignore[attr-defined]
            state = relay_load_state(self.settings, transfer_id)
            if not state:
                self.relay_write_error(404, "Unknown relay transfer")
                return
            if path.exists() and path.stat().st_size == length:
                existing = hashlib.sha256(path.read_bytes()).hexdigest()
                if existing == digest:
                    self.relay_write_json({
                        "Chunk": f"{entry_index}/{chunk_index}",
                        "Length": length,
                        "Sha256": digest,
                        "Unchanged": True,
                    })
                    return
            used = relay_usage_bytes(self.settings)
            previous = path.stat().st_size if path.exists() else 0
            if used - previous + length > limits["MaxTotalBytes"]:
                relay_sweep_transfers(self.settings)
                used = relay_usage_bytes(self.settings)
                previous = path.stat().st_size if path.exists() else 0
                if used - previous + length > limits["MaxTotalBytes"]:
                    self.relay_write_error(507, "The relay quota is full")
                    return
            make_private_dir(path.parent)
            tmp = path.with_suffix(path.suffix + ".tmp")
            tmp.write_bytes(data)
            make_private_file(tmp)
            tmp.replace(path)
            make_private_file(path)
        self.relay_write_json({
            "Chunk": f"{entry_index}/{chunk_index}",
            "Length": length,
            "Sha256": digest,
            "Unchanged": False,
        })

    def relay_transfer_action(self, transfer_id: str, action: str) -> None:
        transfer_id = validated_relay_transfer_id(transfer_id)
        limits = relay_limits(self.settings)
        body = self.read_json_body(min(limits["MaxEnvelopeBytes"], 4096))
        if body is None:
            return
        state = relay_load_state(self.settings, transfer_id)
        if not state:
            self.relay_write_error(404, "Unknown relay transfer")
            return
        sender = str(state.get("SenderDeviceId", ""))
        targets = [str(item) for item in state.get("TargetDeviceIds") or []]
        device = validated_relay_device_id(str(body.get("device_id", "")))
        if action == "pull":
            if device not in targets:
                self.relay_write_error(403, "Only a target device can request a pull")
                return
            with self.server.relay_lock:  # type: ignore[attr-defined]
                state = relay_load_state(self.settings, transfer_id)
                if not state:
                    self.relay_write_error(404, "Unknown relay transfer")
                    return
                pulls = list(state.get("PullRequests") or [])
                if device not in pulls:
                    pulls.append(device)
                    state["PullRequests"] = pulls
                    relay_save_state(self.settings, transfer_id, state)
                    relay_append_event(self.settings, {
                        "Kind": "pull_requested",
                        "TransferId": transfer_id,
                        "SenderDeviceId": sender,
                        "DeviceId": device,
                        "Recipients": [sender],
                    })
            self.relay_write_json({"TransferId": transfer_id, "Queued": True})
            return
        status_value = str(body.get("status", ""))
        if status_value not in RELAY_ACK_STATUSES:
            raise ValueError("status must be completed, declined or cancelled.")
        if device not in targets and device != sender:
            self.relay_write_error(403, "This device cannot acknowledge this transfer")
            return
        cleared = False
        with self.server.relay_lock:  # type: ignore[attr-defined]
            state = relay_load_state(self.settings, transfer_id)
            if not state:
                self.relay_write_json({"TransferId": transfer_id, "Cleared": True})
                return
            acks = dict(state.get("Acks") or {})
            acks[device] = status_value
            state["Acks"] = acks
            relay_save_state(self.settings, transfer_id, state)
            recipients = [item for item in [sender] + targets if item]
            relay_append_event(self.settings, {
                "Kind": "ack",
                "TransferId": transfer_id,
                "SenderDeviceId": sender,
                "DeviceId": device,
                "Status": status_value,
                "Recipients": recipients,
            })
            every_target_done = all(
                str(acks.get(target, "")) in RELAY_ACK_STATUSES for target in targets
            )
            if every_target_done or status_value == "cancelled":
                cleared = relay_purge_transfer(self.settings, transfer_id)
                relay_append_event(self.settings, {
                    "Kind": "cleared",
                    "TransferId": transfer_id,
                    "SenderDeviceId": sender,
                    "Recipients": recipients,
                    "Reason": "acknowledged",
                })
        self.relay_write_json({"TransferId": transfer_id, "Cleared": cleared})

    def relay_create_pairing(self) -> None:
        limits = relay_limits(self.settings)
        body = self.read_json_body(4096)
        if body is None:
            return
        device = validated_relay_device_id(str(body.get("device_id", "")))
        pin = validated_relay_cert_pin(str(body.get("cert_pin", "")))
        name = str(body.get("device_name", "")).strip()[:64]
        public_key = validated_relay_base64(body.get("public_key_b64", ""), "public_key_b64", 256)
        ttl_minutes = max(1, min(int(body.get("ttl_minutes", 10) or 10), 60))
        token = random_token()
        created = now_ms()
        record = {
            "Version": 1,
            "PairToken": token,
            "CreatedUnixMs": created,
            "ExpiresUnixMs": created + ttl_minutes * 60 * 1000,
            "ServerHint": str(self.settings.get("AdvertiseUrl") or client_server_address(self.settings)),
            "Owner": {"device_id": device, "device_name": name, "cert_pin": pin, "public_key_b64": public_key},
            "Claim": {},
        }
        with self.server.relay_lock:  # type: ignore[attr-defined]
            relay_save_pairing(self.settings, token, record)
        self.relay_write_json(relay_public_pairing(record))

    def relay_pairing(self, token: str) -> None:
        record = relay_load_pairing(self.settings, token)
        if not record or int(record.get("ExpiresUnixMs", 0)) <= now_ms():
            self.relay_write_error(404, "This pairing token has expired")
            return
        if self.command == "GET":
            self.relay_write_json(relay_public_pairing(record))
            return
        body = self.read_json_body(4096)
        if body is None:
            return
        device = validated_relay_device_id(str(body.get("device_id", "")))
        existing = dict(record.get("Claim") or {})
        if existing and str(existing.get("device_id", "")) != device:
            self.relay_write_error(409, "This pairing token was already claimed")
            return
        pin = validated_relay_cert_pin(str(body.get("cert_pin", "")))
        name = str(body.get("device_name", "")).strip()[:64]
        public_key = validated_relay_base64(body.get("public_key_b64", ""), "public_key_b64", 256)
        proof = str(body.get("proof", "")).strip()
        if len(proof) > 512:
            raise ValueError("proof is too long.")
        claim = {"device_id": device, "device_name": name, "cert_pin": pin, "public_key_b64": public_key, "proof": proof}
        if existing.get("proof") != proof:
            with self.server.relay_lock:  # type: ignore[attr-defined]
                record["Claim"] = claim
                relay_save_pairing(self.settings, token, record)
        self.relay_write_json(relay_public_pairing(record))

    def write_json(self, value: Dict[str, Any]) -> None:
        data = json.dumps(value, indent=2, sort_keys=True).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)
        self.record(200, bytes_sent=0 if self.command == "HEAD" else len(data))

    def send_text(self, status_code: int, text: str) -> None:
        data = text.encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)
        self.record(status_code, bytes_sent=0 if self.command == "HEAD" else len(data))

    def record(self, status_code: int, bytes_received: int = 0, bytes_sent: int = 0) -> None:
        if hasattr(self.server, "record_request"):
            parsed = urlparse(self.path)
            self.server.record_request(self.client_address[0], self.command, parsed.path.rstrip("/") or "/", status_code, bytes_received, bytes_sent)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=L.t("Run a Paxclip history server."))
    parser.add_argument("--version", action="store_true", help=L.t("Print the Paxclip Server version and exit."))
    parser.add_argument("--config", default=str(Path.cwd() / "Settings" / DEFAULT_CONFIG), help=L.t("Path to server settings JSON."))
    parser.add_argument("--host", help=L.t("Override listen host for this run and save it."))
    parser.add_argument("--advertise-host", help=L.t("Override the host written to connection details for this run and save it."))
    parser.add_argument("--advertise-url", help=L.t("Public HTTPS root written to connection files behind a reverse proxy; may include a nonstandard port. Saves AdvertiseUrl."))
    parser.add_argument("--port", type=int, help=L.t("Override listen port for this run and save it."))
    parser.add_argument("--suggest-port", action="store_true", help=L.t("Print an available persistent server port and exit."))
    parser.add_argument("--database", help=L.t("Override database path and save it."))
    parser.add_argument("--log", help=L.t("Override log path and save it."))
    parser.add_argument("--cert-file", help=L.t("TLS certificate PEM file for direct HTTPS and save it."))
    parser.add_argument("--key-file", help=L.t("TLS private key PEM file for direct HTTPS and save it."))
    parser.add_argument("--create-tls-certificate", action="store_true", help=L.t("Create or renew a private-CA HTTPS certificate, update settings, and exit."))
    parser.add_argument("--list-certificate-ips", action="store_true", help=L.t("Print detected non-loopback IP addresses suitable for a generated HTTPS certificate and exit."))
    parser.add_argument("--cert-host", action="append", default=[], help=L.t("Add a DNS name to a generated HTTPS certificate. May be repeated."))
    parser.add_argument("--cert-ip", action="append", default=[], help=L.t("Add an IP address to a generated HTTPS certificate. May be repeated."))
    parser.add_argument("--new-ca", action="store_true", help=L.t("Replace the private certificate authority when generating HTTPS. Existing clients must trust the new authority."))
    parser.add_argument("--show-ca-fingerprint", action="store_true", help=L.t("Print the configured private authority SHA-256 fingerprint and exit."))
    parser.add_argument("--share-ca", action="store_true", help=L.t("Temporarily share only the public certificate authority over HTTP and exit after one download or the time limit."))
    parser.add_argument("--share-minutes", type=int, default=10, help=L.t("Minutes to share the public authority with --share-ca (1 to 60; default 10)."))
    parser.add_argument("--share-host", help=L.t("Override the listen host used by --share-ca."))
    parser.add_argument("--allow-insecure-remote", action="store_true", help=L.t("Allow non-local HTTP listeners without TLS. Use only behind a VPN, firewall, or reverse proxy."))
    parser.add_argument("--show-token", action="store_true", help=L.t("Print the bearer token and exit."))
    parser.add_argument("--write-connection-info", action="store_true", help=L.t("Write importable and plain text server connection files beside the settings file."))
    parser.add_argument("--create-setup-link", action="store_true", help=L.t("Create a temporary browser setup link and exit."))
    parser.add_argument("--revoke-setup-link", action="store_true", help=L.t("Revoke the current temporary browser setup link and exit."))
    parser.add_argument("--setup-minutes", type=int, default=SETUP_DEFAULT_MINUTES, help=L.format("Lifetime for --create-setup-link (1 to %d; default %d).", SETUP_MAX_MINUTES, SETUP_DEFAULT_MINUTES))
    parser.add_argument("--setup-downloads", type=int, default=SETUP_DEFAULT_DOWNLOADS, help=L.format("Connection-file download limit for --create-setup-link (1 to %d; default %d).", SETUP_MAX_DOWNLOADS, SETUP_DEFAULT_DOWNLOADS))
    parser.add_argument("--setup-base-url", help=L.t("Public HTTP or HTTPS root used when creating a setup link; public addresses require HTTPS. Saves SetupBaseUrl."))
    web_mode = parser.add_mutually_exclusive_group()
    web_mode.add_argument("--enable-web-client", action="store_true", help=L.t("Enable the HTTPS browser client, save settings and exit; restart the server afterwards."))
    web_mode.add_argument("--disable-web-client", action="store_true", help=L.t("Disable the browser client, save settings and exit; restart the server afterwards."))
    parser.add_argument("--show-web-url", action="store_true", help=L.t("Print the enabled HTTPS browser URL and exit; never prints credentials."))
    parser.add_argument("--web-proxy-address", action="append", default=None, help=L.t("Explicit IP of a trusted HTTPS reverse proxy; may be repeated. Proxy must replace Host and X-Forwarded-Proto."))
    parser.add_argument("--list-databases", action="store_true", help=L.t("List database buckets known to this server and exit."))
    parser.add_argument("--list-databases-json", action="store_true", help=L.t("List database buckets as JSON and exit."))
    parser.add_argument("--delete-database", help=L.t("Move one database bucket to DeletedDatabases. Requires --confirm and refuses buckets touched in the last 24 hours unless --force-recent is also passed."))
    parser.add_argument("--prune-databases-days", type=int, help=L.t("List database buckets whose last activity is older than this many days. Add --confirm to move them to DeletedDatabases."))
    parser.add_argument("--confirm", action="store_true", help=L.t("Confirm a database maintenance action that moves buckets to DeletedDatabases."))
    parser.add_argument("--force-recent", action="store_true", help=L.t("Allow --delete-database to move a bucket touched in the last 24 hours. Use only after checking --list-databases-json."))
    return parser.parse_args()


def run_server(
    settings: Dict[str, Any],
    config_path: Path,
    connection_info: Path | None,
    connection_config: Path | None,
) -> int:
    tls_context = create_tls_context(settings)
    validate_network_security(settings)
    if settings.get("WebClientEnabled") is True:
        validate_web_client(settings)
    warn_if_tls_certificate_expiring(settings)
    settings["_TlsCertificateExpires"] = tls_certificate_expiry(settings)
    host = str(settings["Host"])
    port = int(settings["Port"])
    try:
        server = ThreadingServer((host, port), Handler)
    except OSError as error:
        message = (
            f"Paxclip Server could not open {host}:{port}: {error}. "
            "The port may already be in use or reserved by the operating system. "
            "Choose another listening port, then update the address used by Paxclip clients."
        )
        logging.error(message)
        print(message, file=sys.stderr)
        return BIND_ERROR_EXIT_CODE
    server.settings = settings  # type: ignore[attr-defined]
    server.config_path = config_path  # type: ignore[attr-defined]
    if tls_context is not None:
        try:
            # accept() runs on the listener thread; TLS I/O belongs in finish_request's worker.
            server.socket = tls_context.wrap_socket(
                server.socket, server_side=True, do_handshake_on_connect=False
            )
        except Exception:
            server.server_close()
            raise
    stop_reason = "shutdown"

    def request_shutdown(signum: int, _frame: Any) -> None:
        nonlocal stop_reason
        name = signal.Signals(signum).name if signum in {sig.value for sig in signal.Signals} else str(signum)
        stop_reason = name
        logging.info("Paxclip Server received %s.", name)
        Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, request_shutdown)
    signal.signal(signal.SIGINT, request_shutdown)
    logging.info("Paxclip Server %s listening on %s", APP_VERSION, listen_prefix(settings))
    logging.info("Settings: %s", config_path)
    logging.info("Data root: %s", database_root(settings))
    start_backup_prune_thread(settings, server)
    start_database_prune_thread(settings)
    print(L.format("Paxclip Server %s listening on %s", APP_VERSION, listen_prefix(settings)))
    print(L.t("Use --show-token to print the bearer token for client setup."))
    if connection_info:
        print(L.format("Connection details written to %s", connection_info))
    if connection_config:
        print(L.format("Importable connection file written to %s", connection_config))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print()
        print(L.t("Paxclip Server stopping."))
        stop_reason = "keyboard interrupt"
        logging.info("Paxclip Server stopped by keyboard interrupt.")
    finally:
        server.log_runtime_summary(stop_reason)
        server.server_close()
    return 0


def main() -> int:
    args = parse_args()
    if args.version:
        print(APP_VERSION)
        return 0
    if args.suggest_port:
        print(find_available_server_port())
        return 0
    if args.list_certificate_ips:
        for address in discover_certificate_ip_addresses():
            print(address)
        return 0
    if args.port is not None and not 1 <= args.port <= 65535:
        print(L.t("The listening port must be between 1 and 65535."), file=sys.stderr)
        return 2
    config_path = Path(args.config).expanduser().resolve()
    settings, settings_created = load_settings(config_path)
    settings_before_overrides = dict(settings)
    if args.host:
        settings["Host"] = args.host
    if args.advertise_host:
        settings["AdvertiseHost"] = args.advertise_host
    if args.advertise_url:
        settings["AdvertiseUrl"] = args.advertise_url
    if settings.get("AdvertiseUrl"):
        try:
            validated_url = validate_advertise_url(str(settings["AdvertiseUrl"]))
        except ValueError as error:
            print(L.format("Invalid AdvertiseUrl: %s", error), file=sys.stderr)
            return 2
        if args.advertise_url:
            settings["AdvertiseUrl"] = validated_url
    if args.port is not None:
        settings["Port"] = args.port
    if args.database:
        settings["DatabasePath"] = str(Path(args.database).expanduser().resolve())
    if args.log:
        settings["LogPath"] = str(Path(args.log).expanduser().resolve())
    if args.cert_file:
        settings["CertFile"] = str(Path(args.cert_file).expanduser().resolve())
    if args.key_file:
        settings["KeyFile"] = str(Path(args.key_file).expanduser().resolve())
    if args.allow_insecure_remote:
        settings["AllowInsecureRemote"] = True
    if args.web_proxy_address is not None:
        try:
            settings["WebProxyAddresses"] = [str(ipaddress.ip_address(value)) for value in args.web_proxy_address]
        except ValueError:
            print(L.t("Each --web-proxy-address must be an explicit IP address."), file=sys.stderr)
            return 2
    if args.enable_web_client:
        settings["WebClientEnabled"] = True
        try:
            validate_web_client(settings)
        except ValueError as error:
            print(L.format("Could not enable browser access: %s", error), file=sys.stderr)
            return 2
    if args.disable_web_client:
        settings["WebClientEnabled"] = False
    if args.setup_base_url:
        try:
            settings["SetupBaseUrl"] = setup_base_url(settings, args.setup_base_url)
        except ValueError as error:
            print(L.format("Could not save SetupBaseUrl: %s", error), file=sys.stderr)
            return 2
    if settings != settings_before_overrides:
        save_settings(config_path, settings)
    if args.enable_web_client or args.disable_web_client:
        if args.enable_web_client:
            print(L.format("Browser access enabled: %s/web/", client_server_address(settings)))
        else:
            print(L.t("Browser access disabled."))
        print(L.t("Restart Paxclip Server to apply this setting. History and tokens are unchanged."))
        return 0
    if args.show_web_url:
        if settings.get("WebClientEnabled") is not True:
            print(L.t("Browser access is disabled."), file=sys.stderr)
            return 2
        try:
            print(L.format("Browser URL: %s/web/", validate_web_client(settings)))
        except ValueError as error:
            print(L.format("Browser access is unavailable: %s", error), file=sys.stderr)
            return 2
        return 0
    try:
        connection_info = maybe_write_connection_info(config_path, settings, settings_created, args.write_connection_info)
        connection_config = maybe_write_connection_config(config_path, settings, settings_created, args.write_connection_info)
    except RuntimeError as error:
        print(L.format("Could not write the Paxclip Server connection files: %s", error), file=sys.stderr)
        return 1
    configure_logging(settings)

    if args.create_setup_link:
        try:
            url, state = create_setup_link(
                config_path,
                settings,
                args.setup_minutes,
                args.setup_downloads,
                args.setup_base_url or "",
            )
        except (OSError, RuntimeError, ValueError) as error:
            print(L.format("Could not create the temporary setup link: %s", error), file=sys.stderr)
            return 1
        expires = datetime.fromtimestamp(int(state["expires_unix_ms"]) / 1000, tz=timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
        print(L.format("Setup URL: %s", url))
        print(L.format("Expires: %s", expires))
        print(L.format("Connection-file downloads: %d", state['remaining_downloads']))
        print(L.t("Revoke early with --revoke-setup-link."))
        return 0
    if args.revoke_setup_link:
        removed = revoke_setup_link(config_path)
        print(L.t("Temporary setup link revoked.") if removed else L.t("No temporary setup link is active."))
        return 0

    if args.create_tls_certificate:
        certificate_hosts = list(args.cert_host)
        certificate_ips = list(args.cert_ip)
        if not certificate_hosts and not certificate_ips and sys.stdin.isatty():
            try:
                certificate_hosts, certificate_ips = prompt_certificate_names(discover_certificate_ip_addresses())
            except (EOFError, KeyboardInterrupt):
                print(L.t("Certificate creation cancelled."), file=sys.stderr)
                return 130
        try:
            result = create_tls_certificate(config_path, settings, certificate_hosts, certificate_ips, args.new_ca)
        except (OSError, RuntimeError, ValueError) as error:
            print(L.format("Could not create the HTTPS certificate: %s", error), file=sys.stderr)
            return 1
        print(L.format("Certificate authority: %s", result['authority']))
        print(L.format("Server certificate: %s", result['certificate']))
        print(L.format("Server certificate expires: %s", result['expires']))
        print(L.format("Authority SHA-256 fingerprint: %s", result['fingerprint']))
        print(L.t("Import the refreshed .clpconf file in current Paxclip clients, then restart Paxclip Server."))
        print(L.t("Older clients may still require the public authority to be installed in the operating system trust store."))
        return 0
    if args.show_ca_fingerprint:
        try:
            authority = inspect_private_ca(settings)
        except RuntimeError as error:
            print(L.format("Could not inspect the private certificate authority: %s", error), file=sys.stderr)
            return 1
        if authority is None:
            print(L.t("No private certificate authority is configured."), file=sys.stderr)
            return 1
        print(authority["fingerprint"])
        return 0
    if args.share_ca:
        if args.share_minutes < 1 or args.share_minutes > 60:
            raise SystemExit(L.t("--share-minutes must be between 1 and 60."))
        try:
            return share_certificate_authority(settings, args.share_host or "", args.share_minutes)
        except (OSError, RuntimeError, ValueError) as error:
            print(L.format("Could not share the certificate authority: %s", error), file=sys.stderr)
            return 1
    if args.show_token:
        print(settings["AuthToken"])
        return 0
    if args.write_connection_info:
        print(connection_config or default_connection_config_path(config_path))
        return 0
    if args.list_databases or args.list_databases_json:
        print_database_list(settings, args.list_databases_json)
        return 0
    if args.delete_database:
        if not args.confirm:
            return delete_database_bucket(settings, args.delete_database, args.confirm, args.force_recent)
        return run_with_data_root_lock(
            settings,
            lambda: delete_database_bucket(settings, args.delete_database, args.confirm, args.force_recent),
        )
    if args.prune_databases_days is not None:
        if not args.confirm:
            return prune_database_buckets(settings, args.prune_databases_days, args.confirm)
        return run_with_data_root_lock(
            settings,
            lambda: prune_database_buckets(settings, args.prune_databases_days, args.confirm),
        )

    return run_with_data_root_lock(
        settings,
        lambda: run_server(settings, config_path, connection_info, connection_config),
    )


if __name__ == "__main__":
    raise SystemExit(main())
