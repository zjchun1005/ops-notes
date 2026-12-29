---
title: HAProxy 部署實戰：TCP 轉發、HTTP 負載平衡與 Proxy Protocol v2 傳遞真實 IP
slug: haproxy-tcp-http-proxy-protocol-v2
categories: [部署]
tags: [HAProxy, 負載平衡, Proxy Protocol, TCP 轉發, Rocky Linux]
excerpt: HAProxy 是運維工具箱中最可靠的負載平衡器之一，同時能處理 HTTP 與任意 TCP 流量。本文從安裝開始，示範 HTTP 負載平衡、TCP 四層轉發、健康檢查、統計頁面，以及最常被問到的問題：轉發之後，後端怎麼拿到客戶端真實 IP。
visible: PUBLIC
---

## 為什麼選 HAProxy

| 需求 | HAProxy 的表現 |
| --- | --- |
| HTTP 負載平衡 | 支援，含路由、改寫標頭、黏著工作階段 |
| 任意 TCP 轉發 | 支援，遊戲、聊天、資料庫、自訂協定都能轉 |
| 健康檢查 | TCP、HTTP、自訂腳本 |
| 效能 | 單機可處理極高的連線數 |
| 真實 IP 傳遞 | HTTP 用 X-Forwarded-For，TCP 用 Proxy Protocol |

Nginx 也能做 TCP 轉發（stream 模組），但 HAProxy 在健康檢查、統計、連線管理上更細緻，是專職負載平衡器的常見選擇。

## 安裝

Rocky Linux 9：

```bash
dnf -y install haproxy
haproxy -v
systemctl enable haproxy
```

若需要較新版本，可使用社群維護的套件庫，或從原始碼編譯。設定檔位於 `/etc/haproxy/haproxy.cfg`。

## 設定檔結構

```
global      # 全域設定：日誌、行程、TLS
defaults    # 預設值，套用到之後的區段
frontend    # 接收連線的一端
backend     # 後端伺服器群組
listen      # frontend + backend 的合併寫法
```

## 基本全域設定

```haproxy
global
    log /dev/log local0
    maxconn 50000
    user haproxy
    group haproxy
    daemon
    stats socket /run/haproxy/admin.sock mode 660 level admin
    ssl-default-bind-options ssl-min-ver TLSv1.2

defaults
    log     global
    option  dontlognull
    timeout connect 5s
    timeout client  60s
    timeout server  60s
    retries 3
```

## 情境一：HTTP 負載平衡

```haproxy
frontend web_in
    bind :80
    bind :443 ssl crt /etc/haproxy/certs/example.pem alpn h2,http/1.1
    mode http
    option httplog
    option forwardfor
    http-request redirect scheme https unless { ssl_fc }

    acl is_api path_beg /api/
    use_backend api_servers if is_api
    default_backend web_servers

backend web_servers
    mode http
    balance roundrobin
    option httpchk GET /healthz
    http-check expect status 200
    server web1 10.0.1.11:8080 check inter 3s fall 3 rise 2
    server web2 10.0.1.12:8080 check inter 3s fall 3 rise 2

backend api_servers
    mode http
    balance leastconn
    server api1 10.0.2.11:9000 check
    server api2 10.0.2.12:9000 check
```

重點：

- `crt` 指定的 PEM 檔需包含**憑證、中繼憑證與私鑰**，依序串接；
- `option forwardfor` 會加上 `X-Forwarded-For` 標頭；
- `balance leastconn` 適合請求處理時間差異大的 API；
- `fall 3 rise 2`：連續三次失敗標記為下線，連續兩次成功恢復。

### 黏著工作階段

舊的應用若把 Session 存在本機，需要讓同一使用者一直連到同一台：

```haproxy
backend web_servers
    mode http
    balance roundrobin
    cookie SRV insert indirect nocache
    server web1 10.0.1.11:8080 check cookie w1
    server web2 10.0.1.12:8080 check cookie w2
```

長期來看，更好的做法是把 Session 移到 Redis，讓後端無狀態。

## 情境二：TCP 四層轉發

遊戲伺服器、聊天服務、資料庫等非 HTTP 流量：

```haproxy
frontend game_in
    bind :7000
    mode tcp
    option tcplog
    default_backend game_servers

backend game_servers
    mode tcp
    balance source
    option tcp-check
    server g1 10.0.3.11:7000 check
    server g2 10.0.3.12:7000 check
```

`balance source` 依來源 IP 雜湊，讓同一個客戶端連到同一台後端，適合需要連線狀態的服務。

長連線服務記得調整逾時：

```haproxy
    timeout client 1h
    timeout server 1h
    timeout tunnel 1h
```

## 真實 IP 問題

經過 HAProxy 之後，後端看到的來源 IP 都是 HAProxy 的 IP。

- **HTTP 模式**：用 `X-Forwarded-For` 標頭傳遞，後端（例如 Nginx 的 realip 模組）只信任來自 HAProxy 的這個標頭；
- **TCP 模式**：沒有標頭可以加，需要使用 **Proxy Protocol**。

### Proxy Protocol 是什麼

Proxy Protocol 在 TCP 連線建立後、應用資料之前，先送一段標頭告訴後端「原始的來源 IP 與埠是什麼」。

- **v1**：文字格式，例如 `PROXY TCP4 203.0.113.5 10.0.3.1 51234 7000\r\n`；
- **v2**：二進位格式，解析更快，可攜帶額外資訊（TLV）。

### HAProxy 端：送出 Proxy Protocol v2

```haproxy
backend game_servers
    mode tcp
    server g1 10.0.3.11:7000 check send-proxy-v2
    server g2 10.0.3.12:7000 check send-proxy-v2
```

### 後端：必須能解析

**這是最重要的一點：後端必須明確支援並啟用 Proxy Protocol。**否則後端會把這段標頭當成應用資料，導致協定錯誤、連線失敗。

後端是 Nginx 時：

```nginx
stream {
    server {
        listen 7000 proxy_protocol;
        set_real_ip_from 10.0.0.0/16;     # 只信任 HAProxy 所在網段
        proxy_pass 127.0.0.1:7001;
    }
}
```

注意：這個例子只有 Nginx 自己拿得到真實 IP（可用於 `stream` 的日誌與存取控制）。`127.0.0.1:7001` 上的程式看到的來源仍是 Nginx；要繼續往後傳，需加上 `proxy_protocol on;`，而且該程式也要能解析（Nginx 送出的是 v1）。

HTTP 也能用：

```nginx
server {
    listen 8080 proxy_protocol;
    set_real_ip_from 10.0.0.0/16;
    real_ip_header proxy_protocol;
}
```

自行開發的服務（例如 Go、Java、C# 遊戲伺服器），需要使用能解析 Proxy Protocol 的函式庫，並且**只接受來自已知代理 IP 的 Proxy Protocol 標頭**，否則攻擊者可以直連後端並偽造來源 IP。

### 健康檢查與 Proxy Protocol

後端要求每條連線都帶 Proxy Protocol 標頭時，健康檢查也要帶。設了 `send-proxy-v2` 之後，健康檢查**預設就會一起帶**，不用另外設定。

例外是健康檢查用 `port` 或 `addr` 指到別的埠或位址，這時預設不帶，需要的話要明確加上 `check-send-proxy`：

```haproxy
server g1 10.0.3.11:7000 check port 7100 send-proxy-v2 check-send-proxy
```

### 多層轉發

若 HAProxy 前面還有另一層代理（例如雲端負載平衡器）也送了 Proxy Protocol，HAProxy 要先接收：

```haproxy
frontend game_in
    bind :7000 accept-proxy
```

`accept-proxy` 一樣要搭配防火牆，只允許上一層代理連線。

## 統計頁面

```haproxy
listen stats
    bind 127.0.0.1:8404
    mode http
    stats enable
    stats uri /stats
    stats refresh 10s
    stats auth admin:請改成強密碼
```

綁在 `127.0.0.1`，透過 SSH 通道查看，不要直接對外。

## 日誌

HAProxy 預設送到 syslog，Rocky Linux 設定 rsyslog：

```bash
cat > /etc/rsyslog.d/49-haproxy.conf <<'EOF'
$AddUnixListenSocket /var/lib/haproxy/dev/log
local0.* /var/log/haproxy.log
& stop
EOF
mkdir -p /var/lib/haproxy/dev
systemctl restart rsyslog
```

並把 `global` 的 `log` 改為 `log /var/lib/haproxy/dev/log local0`（chroot 環境下）。

## SELinux 與防火牆

```bash
# 讓 HAProxy 能連到任意後端埠
setsebool -P haproxy_connect_any 1

firewall-cmd --permanent --add-port=7000/tcp
firewall-cmd --permanent --add-service=http --add-service=https
firewall-cmd --reload
```

## 驗證與重載

```bash
haproxy -c -f /etc/haproxy/haproxy.cfg   # 檢查語法
systemctl reload haproxy                 # 平滑重載，不中斷現有連線
```

## 常見問題

| 症狀 | 可能原因 |
| --- | --- |
| 後端全部顯示 DOWN | 健康檢查路徑錯誤、SELinux 阻擋、後端防火牆 |
| 後端收到亂碼或協定錯誤 | 送了 Proxy Protocol 但後端沒啟用 |
| 長連線一段時間後斷開 | `timeout client/server/tunnel` 太短 |
| 後端看到的 IP 都一樣 | 沒設定 forwardfor 或 Proxy Protocol，或後端沒有讀取 |

## 結語

HAProxy 的設定語法簡潔，但功能很深。實務上最常卡關的不是負載平衡本身，而是**真實 IP 的傳遞**：HTTP 用 `X-Forwarded-For`，TCP 用 Proxy Protocol v2，兩者都必須在後端明確設定「只信任來自代理的資訊」，才不會留下 IP 偽造的漏洞。

## 參考資料

- HAProxy 官方文件（Configuration Manual）
- Proxy Protocol 規格（haproxy.org/download/…/proxy-protocol.txt）
