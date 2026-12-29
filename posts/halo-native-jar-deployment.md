---
title: 不用 Docker：Halo 2 以 JAR 原生部署到 /opt（systemd + MySQL + Nginx 反代）
slug: halo-native-jar-deployment
categories: [技術]
tags: [halo, java, systemd, mysql, nginx]
excerpt: Halo 官方主推 Docker，但它本質是一個 Spring Boot JAR。本文記錄把 Halo 2.28 原生部署在 /opt/halo 的完整流程，以及 JDK 版本、設定衝突、HEAD 404 等實際踩到的坑。
visible: PUBLIC
---

## 為什麼選擇原生部署

Halo 文件主推 Docker / 1Panel，但如果你：

- 伺服器上已經用面板（例如寶塔）管 Nginx 和 MySQL；
- 希望日誌用 `journalctl` 看、記憶體用 JVM 參數控制；
- 不想為了一個部落格多維護一套 Docker；

那直接跑 JAR 會更乾淨。Halo 就是一個 Spring Boot 應用，`java -jar` 就能啟動。

## 架構

```
訪客 → Cloudflare → Nginx(443, 反代) → 127.0.0.1:8090 Halo(JAR) → 127.0.0.1:3306 MySQL
```

Halo 只聽本機，所有對外流量都經過 Nginx。

## 一、安裝 JDK 21

Halo 2.21 起需要 JDK 21：

```bash
dnf -y install java-21-openjdk-headless
/usr/lib/jvm/jre-21-openjdk/bin/java -version
```

### 坑一：系統預設 java 還是舊版

裝完執行 `java -version` 可能還是 1.8，因為系統上原本就有別的 JDK（面板或其他套件帶進來的）。

**不要急著改系統預設**，以免影響其他程式。在 systemd 裡寫 JDK 21 的完整路徑即可：

```
/usr/lib/jvm/jre-21-openjdk/bin/java
```

`jre-21-openjdk` 是軟連結，dnf 升級 21 的小版本時會自動指向新版，不用改設定。

## 二、建立目錄與帳號

```bash
useradd -r -M -d /opt/halo -s /sbin/nologin halo
mkdir -p /opt/halo/data
```

## 三、下載 JAR

先查最新版本：

```bash
curl -s https://api.github.com/repos/halo-dev/halo/releases/latest \
  | grep -E '"tag_name"|browser_download_url.*\.jar"'
```

下載並用軟連結指向實際版本：

```bash
cd /opt/halo
HALO_VER=2.28.1
wget https://dl.halo.run/release/halo-${HALO_VER}.jar -O halo-${HALO_VER}.jar \
  || wget https://github.com/halo-dev/halo/releases/download/v${HALO_VER}/halo-${HALO_VER}.jar -O halo-${HALO_VER}.jar
ln -sfn halo-${HALO_VER}.jar halo.jar
```

用軟連結的好處：**升級和回滾都只是改連結**。

## 四、建立資料庫

```sql
CREATE DATABASE halo DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
CREATE USER 'halo'@'127.0.0.1' IDENTIFIED BY '強密碼';
GRANT ALL PRIVILEGES ON halo.* TO 'halo'@'127.0.0.1';
FLUSH PRIVILEGES;
```

## 五、application.yaml

`/opt/halo/application.yaml`：

```yaml
server:
  port: 8090
  address: 127.0.0.1
spring:
  r2dbc:
    url: r2dbc:pool:mysql://127.0.0.1:3306/halo
    username: halo
    password: 強密碼
  sql:
    init:
      mode: always
      platform: mysql
halo:
  work-dir: /opt/halo/data
  external-url: https://blog.example.com
```

### 坑二：forward-headers 設定衝突

網路上很多教學會加一行 `server.forward-headers-strategy: native`。在新版 Halo 上這會直接啟動失敗：

```
The following configuration properties are mutually exclusive:
    server.forward-headers-strategy
    server.request.header.forwarded.strategy
```

原因是 Halo 自己的 `application.yaml` 已經用新屬性名設定了轉發標頭策略，兩者同時存在 Spring 就拒絕啟動。**把 `forward-headers-strategy` 那行刪掉即可**，Halo 內建的設定已經能正確處理反代標頭。

### 坑三：external-url 要和實際網址一致

`external-url` 決定 Halo 產生的所有絕對連結。填錯的話，後台會提示「外部訪問地址與當前訪問地址不一致」，文章連結也可能跳到錯的網域。

## 六、systemd

`/etc/systemd/system/halo.service`：

```ini
[Unit]
Description=Halo
After=network-online.target mysqld.service
Wants=network-online.target

[Service]
Type=simple
User=halo
Group=halo
WorkingDirectory=/opt/halo
ExecStart=/usr/lib/jvm/jre-21-openjdk/bin/java -server -Xms512m -Xmx1g \
  -jar /opt/halo/halo.jar \
  --spring.config.additional-location=optional:file:/opt/halo/
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
ProtectSystem=full
ReadWritePaths=/opt/halo

[Install]
WantedBy=multi-user.target
```

```bash
chown -R halo:halo /opt/halo
chmod 600 /opt/halo/application.yaml
systemctl daemon-reload
systemctl enable --now halo
journalctl -u halo -f
```

看到 `Started Application` 就成功了。

### 記憶體怎麼抓

- 個人部落格：`-Xms512m -Xmx1g` 綽綽有餘；
- 外掛多、流量大：`-Xmx2g`；
- 觀察實際用量：`systemctl status halo` 的 Memory 欄位。

## 七、確認服務

### 坑四：curl -I 回 404 不代表壞掉

```bash
curl -I http://127.0.0.1:8090        # 404
```

`-I` 送的是 HEAD 請求，Halo 的頁面路由主要處理 GET。改用 GET：

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8090/console   # 302
```

另外，**初始化完成之前首頁 `/` 本來就是 404**——還沒有啟用任何主題。到 `/console` 完成初始化後，預設主題會自動安裝，首頁就正常了。

## 八、Nginx 反代

```nginx
server {
    listen 443 ssl;
    http2 on;
    server_name blog.example.com;

    ssl_certificate     /etc/nginx/ssl/blog.pem;
    ssl_certificate_key /etc/nginx/ssl/blog.key;

    client_max_body_size 100m;   # 上傳附件

    location / {
        proxy_pass http://127.0.0.1:8090;
        proxy_http_version 1.1;
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
```

### 坑五：proxy_set_header 寫在 location 外面不會生效

Nginx 的規則是：**只要 location 裡自己寫了任何一條 `proxy_set_header`，外層的全部不繼承**。面板產生的反代設定通常在 location 裡已經有一堆 header，你在外層補的 `X-Forwarded-Proto` 就等於沒寫。要補就補在 location 裡面。

## 九、升級與回滾

```bash
# 升級前備份
mysqldump --single-transaction halo | gzip > /root/halo-$(date +%F).sql.gz
tar czf /root/halo-data-$(date +%F).tgz -C /opt/halo data

# 換版本
cd /opt/halo
NEW=2.28.2
wget https://dl.halo.run/release/halo-${NEW}.jar -O halo-${NEW}.jar
chown halo:halo halo-${NEW}.jar
ln -sfn halo-${NEW}.jar halo.jar
systemctl restart halo
```

出問題就把連結指回舊版再重啟。跨小版本（例如 2.28 → 2.29）升級前一定要看 Release Notes，外掛可能要一起升。

## 十、要備份什麼

| 項目 | 位置 |
| --- | --- |
| 文章、設定、使用者 | MySQL `halo` 資料庫 |
| 主題、外掛、附件 | `/opt/halo/data` |
| 啟動設定 | `/opt/halo/application.yaml` |

三樣都備份，才能完整還原。

## 結語

原生部署 Halo 的步驟其實比 Docker 還少，真正會卡住的都是細節：JDK 路徑、設定屬性衝突、Nginx header 繼承。把這幾個坑記下來，下次十分鐘就能裝好。
