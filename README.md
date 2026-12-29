# ops-notes

運維與資安筆記，主題以反向代理、流量轉發、入口防護和漏洞處理為主。

部落格：[blog.10052000.xyz](https://blog.10052000.xyz)

## 漏洞處理

- [Vim CVE-2026-160591：緩解與離線 RPM 自行編譯](posts/vim-cve-2026-160591-offline-rpm.md)
  搭配腳本：[build-vim-rpm.sh](scripts/build-vim-rpm.sh)（已在 Ubuntu 24.04 測試打包流程，尚未在 RHEL / Rocky 實測）

## 反向代理與轉發

- [Nginx 取得真實 IP：realip、X-Forwarded-For 與防偽造](posts/nginx-realip-x-forwarded-for.md)
- [HAProxy：TCP 轉發、HTTP 負載平衡與 Proxy Protocol v2](posts/haproxy-tcp-http-proxy-protocol-v2.md)

## 入口防護

- [WAF 的角色與極限：虛擬修補](posts/waf-virtual-patching-limits.md)
- [撞庫攻擊防禦：從 Nginx 限流到通行金鑰](posts/credential-stuffing-defense-guide.md)
- [DNS 劫持的四種樣貌與防禦](posts/dns-hijacking-types-defense.md)

## 部署

- [Halo 2 以 JAR 原生部署（systemd + MySQL + Nginx）](posts/halo-native-jar-deployment.md)

---

文章使用 AI 協助起草。設定範例中的網域、IP 與密碼皆為示意，套用前請先在測試環境驗證。
