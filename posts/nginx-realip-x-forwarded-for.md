---
title: Nginx 取得真實 IP：realip 模組、X-Forwarded-For 與防偽造
slug: nginx-realip-x-forwarded-for
categories: [技術]
tags: [nginx, realip, cloudflare, 安全, 反向代理]
excerpt: 網站經過 CDN 和多層反代後，日誌裡全是代理 IP。本文說明 X-Forwarded-For 的結構、realip 模組三個指令的作用、多層代理的設定方式，以及如何防止用戶偽造 IP 繞過限流。
visible: PUBLIC
---

## 問題

網站前面掛了 Cloudflare，後面又有一層 Nginx 反代，結果：

- access log 全是 Cloudflare 的 IP；
- `limit_req` 限流把所有人當成同幾個 IP；
- 應用程式記錄的登入 IP 全錯。

要解決，得先搞懂 `X-Forwarded-For`。

## X-Forwarded-For 的結構

每經過一層代理，代理就把「**它看到的來源 IP**」附加到 XFF 尾端：

```
X-Forwarded-For: 客戶端IP, 代理1 IP, 代理2 IP
```

重點：

- **最左邊**是客戶端自稱的 IP——**可以被偽造**；
- 越右邊越可信，因為是你自己的代理加上去的；
- 最後一跳的 IP 不在 XFF 裡，而是連線本身的 `$remote_addr`。

### 偽造示範

```bash
curl -H 'X-Forwarded-For: 1.2.3.4' https://example.com/
```

如果你的應用程式直接取 XFF 第一個值，就會以為這個請求來自 `1.2.3.4`。拿這個 IP 做限流或封鎖，等於讓攻擊者自己決定被限的是誰。

## realip 模組的三個指令

Nginx 的 `ngx_http_realip_module`（大多數發行版預設編譯）用來**把 `$remote_addr` 改寫成真實 IP**：

```nginx
set_real_ip_from 173.245.48.0/20;   # 信任的代理網段（可多行）
real_ip_header   X-Forwarded-For;   # 從哪個 header 取真實 IP
real_ip_recursive on;               # 從右往左跳過所有信任的代理
```

### real_ip_recursive 的差別

假設：

```
X-Forwarded-For: 1.2.3.4, 203.0.113.9, 10.0.0.5
$remote_addr = 10.0.0.6
```

信任 `10.0.0.0/8`：

| recursive | 結果 | 說明 |
| --- | --- | --- |
| off | `10.0.0.5` | 只取 XFF 最後一個 |
| on | `203.0.113.9` | 從右往左，跳過所有信任的 IP，取第一個不信任的 |

`1.2.3.4` 是客戶端自己塞的偽造值，**不會被採用**——因為 `203.0.113.9` 已經是第一個「不在信任清單」的 IP，它才是真實連到你代理的人。

這就是 realip 防偽造的核心：**只信任你自己控制的代理所加上的部分**。

## 場景一：前面只有 Cloudflare

Cloudflare 會在 `CF-Connecting-IP` 放真實 IP，比解析 XFF 更簡單：

```nginx
# /etc/nginx/conf.d/cloudflare_realip.conf（放在 http {} 層級）
set_real_ip_from 173.245.48.0/20;
set_real_ip_from 103.21.244.0/22;
# ... 其餘 Cloudflare 網段
real_ip_header CF-Connecting-IP;
```

網段清單用腳本自動產生，避免手抄過期：

```bash
#!/usr/bin/env bash
set -euo pipefail
OUT=/etc/nginx/conf.d/cloudflare_realip.conf

# 任何一份清單下載失敗就直接結束，保留原本的設定
V4=$(curl -fsS https://www.cloudflare.com/ips-v4)
V6=$(curl -fsS https://www.cloudflare.com/ips-v6)
[ -n "$V4" ] && [ -n "$V6" ]

{
  for ip in $V4 $V6; do echo "set_real_ip_from $ip;"; done
  echo "real_ip_header CF-Connecting-IP;"
} > "$OUT.new"

if [ -f "$OUT" ]; then cp -p "$OUT" "$OUT.bak"; fi
mv "$OUT.new" "$OUT"
if nginx -t; then
  systemctl reload nginx
else
  # 語法檢查失敗就還原
  if [ -f "$OUT.bak" ]; then mv "$OUT.bak" "$OUT"; else rm -f "$OUT"; fi
  exit 1
fi
```

每週用 cron 跑一次。

**一定要設 `set_real_ip_from`**。如果偷懶寫成 `set_real_ip_from 0.0.0.0/0`，任何人直連源站帶一個假的 `CF-Connecting-IP` 都會被採信。

## 場景二：三層代理（CDN → 前端 Nginx → 後端 Nginx）

```
客戶端 → CDN → 前端 Nginx(10.0.1.10) → 後端 Nginx(10.0.2.20) → 應用
```

### 前端 Nginx

```nginx
set_real_ip_from <CDN 網段>;
real_ip_header X-Forwarded-For;
real_ip_recursive on;

location / {
    proxy_pass http://10.0.2.20;
    proxy_set_header X-Real-IP $remote_addr;                       # 已是真實 IP
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
}
```

### 後端 Nginx

```nginx
set_real_ip_from 10.0.1.0/24;     # 只信任前端
real_ip_header X-Real-IP;

location / {
    proxy_pass http://app;
    proxy_set_header X-Real-IP $remote_addr;
}
```

後端只信任前端送來的 `X-Real-IP`，而前端的 `X-Real-IP` 是用 realip 算過的 `$remote_addr`，客戶端再怎麼塞 header 都影響不到。

### $proxy_add_x_forwarded_for 與覆寫的差別

| 寫法 | 效果 |
| --- | --- |
| `$proxy_add_x_forwarded_for` | 保留原本的 XFF，再附加 `$remote_addr` |
| `$remote_addr` | 直接覆寫成單一 IP，丟掉前面的鏈 |

最外層（面對公網的那層）如果不信任任何上游，建議**覆寫**，把客戶端自帶的 XFF 丟掉。

## 驗證

在 log_format 裡同時記錄幾個值：

```nginx
log_format realip '$remote_addr | realip_remote=$realip_remote_addr '
                  '| xff="$http_x_forwarded_for" | cf="$http_cf_connecting_ip"';
access_log /var/log/nginx/realip.log realip;
```

- `$remote_addr`：realip 改寫後的值；
- `$realip_remote_addr`：改寫前的原始連線 IP。

然後用偽造 header 打一次：

```bash
curl -H 'X-Forwarded-For: 1.2.3.4' https://example.com/
tail -1 /var/log/nginx/realip.log
```

`$remote_addr` 應該是你的真實 IP，**不是** `1.2.3.4`。

## 限流要用改寫後的 IP

```nginx
limit_req_zone $binary_remote_addr zone=login:10m rate=5r/m;
```

`$binary_remote_addr` 會跟著 realip 改寫，所以 realip 設對了，限流才會對每個真實用戶生效。

## 常見錯誤

1. **`set_real_ip_from` 範圍太大**：等於誰都能偽造。
2. **忘了 `real_ip_recursive on`**：多層代理時拿到的是中間代理 IP。
3. **realip 寫在 `server` 而不是 `http`**：只對某些站生效，排查時很混亂。
4. **CDN 網段過期**：新節點的請求沒被改寫，日誌裡偶爾冒出 CDN IP。

## 結語

取得真實 IP 的原則只有一句：**只信任你自己控制的那一段**。`set_real_ip_from` 寫明信任誰，`real_ip_recursive` 讓 Nginx 從右往左找到第一個不可信的位置，剩下的交給模組處理。
