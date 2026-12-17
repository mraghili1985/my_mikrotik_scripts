# راه‌اندازی خودکار سرور IKEv2 روی میکروتیک (EAP-RADIUS)

نسخه‌ی استانداردشده‌ی داکیومنت قبلی. همه‌چیز در یک اسکریپت است: ساعت و NTP، گواهی Let's Encrypt، IPsec، فایروال و RADIUS.

## فایل‌ها

| فایل | کار |
|---|---|
| `ikev2-install.rsc` | اسکریپت نصب روی روتر (RouterOS v7). اجرای دوباره‌اش بی‌خطر است |
| `ikev2-uninstall.rsc` | حذف هر چیزی که نصب ساخته (گواهی‌ها می‌مانند) |
| `ikev2-warp.rsc` | اختیاری: خروج اینترنت کاربران IKEv2 از Cloudflare WARP |
| `deploy.ps1` | نصب از ویندوز با SSH، بدون نیاز به `python -m http.server` |
| `client-windows.ps1` | ساخت کانکشن VPN روی کلاینت ویندوز |

## پیش‌نیازها (چک‌لیست قبل از نصب)

1. RouterOS نسخه‌ی ۷، ترجیحاً آخرین stable (دستور `add-acme` در نسخه‌های قدیمی نیست).
2. یک دامنه (مثلاً `vpn1.example.com`) که رکورد A آن به IP همین روتر اشاره کند.
3. پورت TCP 80 از اینترنت به روتر باز باشد و سرویس `www` روی پورت 80 باشد (برای Let's Encrypt).
4. سرویس `ssh` روشن باشد (فقط برای `deploy.ps1`).
5. پنل RADIUS (User Manager یا پنل خودتان) آماده باشد و آدرس و secret آن را داشته باشید.
6. لازم نیست رنج pool را از قبل چک کنید: اسکریپت خودش یک رنج آزاد انتخاب می‌کند (بخش «رنج pool» پایین).

## روش ۱: نصب از ویندوز (پیشنهادی)

```powershell
.\deploy.ps1 -Router 1.2.3.4 -Domain vpn1.example.com -RadiusAddr 5.6.7.8 -RadiusSecret "SECRET"
```

پارامترهای اختیاری: `-User` (پیش‌فرض admin)، `-Port`، `-KeyFile`، `-PoolNet 10.77.0.0/22 -PoolRange 10.77.0.10-10.77.3.250` (فقط اگر رنج خاصی می‌خواهید)، `-Interim 1m`، `-Dns "8.8.8.8,1.1.1.1"`، `-Force`.

حذف:

```powershell
.\deploy.ps1 -Router 1.2.3.4 -Uninstall
```

## روش ۲: نصب دستی روی روتر

1. بالای `ikev2-install.rsc` بخش `SETTINGS` را ویرایش کنید (حداقل `domain`، و اگر لازم است `radiusAddr` و `radiusSecret`).
2. فایل را با Winbox (Files) یا scp روی روتر بگذارید.
3. در ترمینال روتر:
   ```
   /import file-name=ikev2-install.rsc verbose=no
   ```

## روش ۳: مستقیم از گیت‌هاب با fetch

بدون ویرایش فایل؛ تنظیمات با متغیر global داده می‌شوند. در ترمینال روتر:

```
:global ikev2Domain "vpn1.example.com"
/tool fetch url="https://raw.githubusercontent.com/mraghili1985/my_mikrotik_scripts/main/ikev2-install.rsc" dst-path=ikev2-install.rsc
/import file-name=ikev2-install.rsc verbose=no
/file remove ikev2-install.rsc
```

متغیرهای اختیاری (قبل از import):

| متغیر | مثال |
|---|---|
| `ikev2PoolNet` و `ikev2PoolRange` | `"10.67.0.0/22"` و `"10.67.0.10-10.67.3.250"` (فقط اگر رنج خاصی می‌خواهید) |
| `ikev2Dns` | `"8.8.8.8,1.1.1.1"` |
| `ikev2RadiusAddr` و `ikev2RadiusSecret` | `"1.2.3.4"` و `"secret"` |
| `ikev2Force` | `true` (فقط اگر سرور IKEv2 دیگری روی روتر هست و می‌خواهید غیرفعال شود) |

بعد از نصب موفق این متغیرها (و secret) از روی روتر پاک می‌شوند.

نکته‌ها:
- روتر باید به `raw.githubusercontent.com` دسترسی داشته باشد؛ از بعضی شبکه‌های ایران فیلتر است. در آن صورت از روش ۱ استفاده کنید.
- `main` همیشه آخرین نسخه است. برای نسخه‌ی ثابت، به جای `main` شناسه‌ی commit را بگذارید.

## رنج pool

پیش‌فرض `auto` است:

1. اگر IKEv2 قبلاً با همین اسکریپت نصب شده و رنجش هنوز آزاد است، همان رنج می‌ماند (کاربران آدرسشان عوض نمی‌شود).
2. وگرنه اولین `/22` آزاد از `10.66.0.0/22` تا `10.99.0.0/22` انتخاب می‌شود.

«آزاد» یعنی با این‌ها هم‌پوشانی ندارد: آدرس‌ها و شبکه‌های روتر، routeها، رول‌های NAT که `src-address` دارند (به‌جز رول‌های سراسری مثل `10.0.0.0/8` که فقط pool جدید را هم NAT می‌کنند)، و IP poolهای دیگر.

اگر رنج را خودتان بدهید (`-PoolNet`/`-PoolRange` یا `ikev2PoolNet`/`ikev2PoolRange`) و در حال استفاده باشد، اسکریپت قبل از هر تغییری با پیام واضح متوقف می‌شود، مثلاً:

```
Pool 10.66.0.0/22 overlaps NAT rule for 10.66.0.0/16. Choose another poolNet, or leave it on auto.
```

## اسکریپت دقیقاً چه کار می‌کند

| مرحله | توضیح |
|---|---|
| بررسی اولیه | نسخه‌ی v7، تنظیم‌شدن دامنه، resolve شدن دامنه، انتخاب رنج pool آزاد |
| محافظ | تانل‌های site-to-site و IKEv1/L2TP دست نمی‌خورند. اگر سرور IKEv2 دیگری با آدرس `0.0.0.0/0` روی روتر باشد، اسکریپت قبل از هر تغییری **متوقف می‌شود**. با `force=true` آن identity را فقط **غیرفعال** می‌کند (پاک نمی‌کند) |
| ساعت و NTP | `Asia/Tehran` و سرورهای `ir.pool.ntp.org`، `0.asia.pool.ntp.org`، `time.day.ir` |
| پاک‌سازی | آبجکت‌های نصب قبلی (`ikev2-*` و کامنت‌های `ikev2`) حذف و از نو ساخته می‌شوند |
| گواهی | `add-acme` برای دامنه، صبر تا حداکثر ۱۸۰ ثانیه تا `next update`؛ اگر گواهی معتبر هست دوباره نمی‌گیرد |
| تمدید | اگر `www` محدود است، scheduler ساعتی `ikev2-acme-www` آن را فقط در زمان تمدید باز می‌کند |
| زنجیره | دانلود و import سه گواهی `yr1`، `yr2`، `rootyr` |
| IPsec | pool، mode-config، proposal، policy group و template، profile، peer، identity (مثل داکیومنت) |
| فایروال | باز کردن UDP 500/4500 و ESP، اجازه‌ی forward ترافیک IPsec، NAT، MSS؛ و انتقال خودکار همه‌ی این رول‌ها **بالای** رول‌های drop و fasttrack |
| RADIUS | اضافه کردن سرور (اگر داده شده) و اضافه کردن `ipsec` به service همه‌ی رکوردهای `/radius` |
| Accounting | `/ip ipsec settings` با `accounting=yes`، `interim-update=20s` (قابل تغییر با `-Interim` یا `ikev2Interim`)، `xauth-use-radius=yes`؛ و `/radius incoming accept=yes` تا پنل بتواند کاربر را قطع کند |

مقادیر ثابت (برای همه‌ی روترها یکسان):

| مورد | مقدار |
|---|---|
| Proposal | `sha256,sha1` / `aes-256-cbc,aes-128-cbc` / PFS none |
| Profile | `sha256` / `aes-256,aes-128` / `modp2048,ecp256,modp1024` / NAT-T |
| Identity | `eap-radius`، `my-id=auto`، `remote-id=ignore`، `generate-policy=port-strict` (با `my-id=fqdn` ویندوز وصل نمی‌شود) |
| MSS | 1360 |
| DNS کلاینت | `8.8.8.8,1.1.1.1` |

`sha1` و `modp1024` فقط برای تنظیمات پیش‌فرض ویندوز هستند. اگر همه‌ی کلاینت‌های ویندوز با `client-windows.ps1` ساخته شوند، می‌شود آن‌ها را حذف کرد.

## بعد از نصب

1. روتر را به‌عنوان NAS در پنل اضافه کنید (IP روتر + همان secret).
2. در پنل، سرویس کاربر باید `ipsec` را شامل شود.
3. کلاینت‌ها را تست کنید:

| کلاینت | تنظیم |
|---|---|
| ویندوز | `.\client-windows.ps1 -Server vpn1.example.com` بعد Connect و نام کاربری/رمز |
| iOS | Settings > VPN > Add > IKEv2؛ Server و Remote ID هر دو = دامنه؛ Local ID خالی؛ User Authentication = Username |
| اندروید (strongSwan) | IKEv2 EAP (Username/Password)؛ Server = دامنه؛ CA خودکار |
| اندروید (داخلی، ۱۱+) | IKEv2/IPSec MSCHAPv2؛ Server identifier = دامنه |

## خروجی از WARP (اختیاری)

بعد از نصب IKEv2، این اسکریپت ترافیک اینترنت کاربران را از Cloudflare WARP خارج می‌کند (RouterOS 7.13 به بالا):

```
/tool fetch url="https://raw.githubusercontent.com/mraghili1985/my_mikrotik_scripts/main/ikev2-warp.rsc" dst-path=ikev2-warp.rsc
/import file-name=ikev2-warp.rsc verbose=no
/file remove ikev2-warp.rsc
```

| مورد | توضیح |
|---|---|
| حساب | یک حساب رایگان WARP خودکار ثبت می‌شود (اینترفیس WireGuard به اسم `wg-warp`)، با آدرس IPv4 و IPv6 حساب. یا پروفایل wgcf خودتان (پایین) |
| endpoint | `engage.cloudflareclient.com:2408` (روتر خودش resolve می‌کند) |
| مسیر | فقط ترافیک شبکه‌ی کلاینت‌ها (از policy template آی‌پی‌سک خوانده می‌شود) از routing table `ikev2-warp` خارج می‌شود؛ خود روتر، شبکه‌های خصوصی و تونل‌های دیگر عوض نمی‌شوند |
| MTU | MTU وارپ 1280 است؛ MSS خودکار با آن تنظیم می‌شود |
| قطعی | netwatch هر ۱۰ ثانیه `1.0.0.1` را از داخل WARP پینگ می‌کند؛ اگر جواب ندهد کاربران مستقیم خارج می‌شوند و بعد از وصل شدن دوباره از WARP |
| اجرای دوباره | بی‌خطر است؛ ثبت WARP (کلید `wg-warp`) نگه داشته می‌شود |

بررسی: کاربر وصل‌شده آدرس `https://www.cloudflare.com/cdn-cgi/trace` را باز کند؛ باید `warp=on` ببیند.

حساب جدید (وقتی حساب قبلی دیگر جواب نمی‌دهد و handshake قدیمی می‌ماند):

```
:global ikev2WarpRenew true
/import file-name=ikev2-warp.rsc verbose=no
```

### استفاده از پروفایل wgcf

اگر روتر به API کلادفلر دسترسی ندارد یا می‌خواهید حساب را روی کامپیوتر بسازید، با [wgcf](https://github.com/ViRb3/wgcf/releases/latest) بسازید:

```
wgcf register
wgcf generate
```

بعد مقادیر فایل `wgcf-profile.conf` را بدهید:

```
:global ikev2WarpKey "PrivateKey از بخش [Interface]"
:global ikev2WarpAddr6 "آدرس IPv6 از خط Address، مثل 2606:4700:110:xxxx:...:xxxx"
/import file-name=ikev2-warp.rsc verbose=no
```

| متغیر | لازم؟ | پیش‌فرض |
|---|---|---|
| `ikev2WarpKey` | بله | — |
| `ikev2WarpAddr6` | نه | بدون IPv6 |
| `ikev2WarpAddr4` | نه | `172.16.0.2` |
| `ikev2WarpPeerKey` | نه | `bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=` (PublicKey کلادفلر) |

`/32` و `/128` آخر آدرس‌ها اشکالی ندارد. اسکریپت کلید را بررسی می‌کند (۴۴ کاراکتر) و بعد از اجرا همه‌ی متغیرها را پاک می‌کند تا کلید در متغیر global نماند. یک پروفایل را هم‌زمان روی دو دستگاه استفاده نکنید.

حذف:

```
:global ikev2WarpRemove true
/import file-name=ikev2-warp.rsc verbose=no
```

نکته‌ها:
- روتر باید به `api.cloudflareclient.com` (ثبت، با wgcf لازم نیست) و `engage.cloudflareclient.com` روی UDP 2408 دسترسی داشته باشد؛ از داخل ایران معمولاً بسته است.
- ثبت از API غیررسمی کلادفلر استفاده می‌کند و ممکن است روزی تغییر کند.
- آدرس `1.0.0.1` برای خود روتر همیشه از WARP می‌رود (برای چک کردن).

## عیب‌یابی

```
/log print where topics~"ipsec"
/ip ipsec active-peers print
/certificate print detail where name=ikev2-server
/radius monitor 0
```

- گواهی صادر نمی‌شود: DNS دامنه و باز بودن TCP 80 از بیرون را چک کنید، بعد نصب را دوباره اجرا کنید.
- وصل می‌شود ولی اینترنت ندارد: رول NAT با کامنت `ikev2` و رول‌های forward را در `/ip firewall` ببینید.
- خطای احراز هویت: لاگ RADIUS در پنل و `service` رکورد `/radius`.

## نکات امنیتی

- رول `ikev2-acme` پورت 80 را در فایروال باز نگه می‌دارد، چون تمدید خودکار گواهی به آن نیاز دارد.
- اگر سرویس `www` به چند IP محدود باشد (`available-from`):
  - موقع نصب، محدودیت فقط تا صدور گواهی برداشته می‌شود و بعد برمی‌گردد.
  - اسکریپت `ikev2-acme-www` با scheduler ساعتی نصب می‌شود. از روز تمدید (تاریخ `next update at` در `acme-status`) محدودیت را برمی‌دارد و بعد از تمدید موفق دوباره می‌گذارد. محدودیت قبلی در comment همان اسکریپت ذخیره است.
  - اگر محدودیت `www` را بعداً دستی عوض کردید، نصب را دوباره اجرا کنید تا مقدار ذخیره‌شده به‌روز شود.
- اگر پورت 80 با dst-nat به جای دیگری فرستاده می‌شود (مثلاً کانتینری که خودش گواهی Let's Encrypt می‌گیرد)، Let's Encrypt به `www` روتر نمی‌رسد:
  - موقع نصب، همان رول‌های dst-nat فقط تا صدور گواهی غیرفعال و بعد دوباره فعال می‌شوند.
  - اسکریپت `ikev2-acme-nat` با scheduler ساعتی از روز تمدید آن رول‌ها را غیرفعال و بعد از تمدید دوباره فعال می‌کند. اگر تا ۲ روز تمدید نشد، رول‌ها را برمی‌گرداند و تا تمدید بعدی دست نمی‌زند (لاگ error). شناسه‌ی رول‌ها و وضعیت در comment همان اسکریپت است.
  - حذف (`ikev2-uninstall.rsc`) اگر رول‌ها در همان لحظه غیرفعال باشند، فعالشان می‌کند.
- اگر `www` محدود نیست، WebFig روی پورت 80 به اینترنت باز است؛ رمز ادمین قوی بگذارید.
- کاربران VPN به شبکه‌ی داخلی روتر هم دسترسی دارند (رول‌های forward). اگر نباید داشته باشند، باید رول drop جدا اضافه شود.
- آدرس‌های زنجیره‌ی Let's Encrypt (`chainUrls`) ممکن است عوض شوند؛ در آن صورت فقط همان تنظیم را به‌روز کنید.
