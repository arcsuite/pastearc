# نقشه راه مهندسی و توسعه PasteArc (Engineering Roadmap)

- **وضعیت سند:** نسخه 1.2 — هم‌تراز با `Docs/PRINCIPLES.md` (نسخه 1.5)
- **تاریخ:** 2026-12-09
- **معماری هدف:** ۱۰۰٪ بومی macOS 14.0+ (Apple Silicon `arm64`)، Swift 6 Strict Concurrency، پشتیبانی دوگانه Direct Edition و Mac App Store Sandbox

---

## فاز ۱ — اسکلت مهندسی، معماری ماژولار و زیرساخت Xcode *(تکمیل شد)*
- ۷ کتابخانه کاملاً ایزوله (`CoreModels`، `PrivacyShield`، `StorageEngine`، `ClipboardEngine`، `ContentIntelligence`، `PasteDispatch`، `DesignSystem`) + تارگت `PasteArcApp`، Entitlements بدون مجوز شبکه و تست‌های واحد پایه.

## فاز ۲ — موتور هسته، ذخیره‌سازی پرسرعت SQLite FTS5 و سپر حریم خصوصی *(تکمیل شد)*
- `SQLiteFTS5ClipStore` بومی با WAL و سقف کش ۴ مگابایت، `ContentAddressedBlobStore` با SHA-256، اعتبارسنجی مسیر و Orphan GC، `MemoryAwareThumbnailCache` با ImageIO Downsampling و `DispatchSourceMemoryPressure`، پایش تطبیقی کم‌مصرف (Low Power Mode) و پشتیبانی واقعی از فایل‌ها، تصاویر و Rich Text.

## فاز ۳ — لنز هوشمند محتوا و موتور تبدیل آفلاین (برگه برنده ۱) *(تکمیل شد)*
- `VisionOCREngine` آفلاین، تبدیل دقیق رنگ به **OKLCH/Hex/RGB** با کنتراست WCAG، تشخیص زبان کد + Syntax Tokenizer + فرمت SQL/JSON، تبدیل CSV/TSV به Markdown، زنجیره Regex و PII Redaction.

## فاز ۴ — سیستم طراحی، نماهای یکپارچه، Clip Map، Revolver و صف پیست بصری (برگه برنده ۲) *(تکمیل شد)*
- `DesignSystem` با Liquid Glass و Solid Mode، کنترلر چندمانیتوره/تمام‌صفحه `FloatingPanelController`، چهار نمای یکپارچه (Split List، Horizontal Grid، Compact List و Clip Map)، Revolver HUD، نوار پین‌بوردها و سطل زباله ۳۰ روزه، پنل `ContentLensInspectorView` و ریل `PasteSequenceDrawerView`.

## فاز ۵ — شورتکات‌های کاستوم، دسترسی‌پذیری، تنظیمات حرفه‌ای، امنیت و پایداری *(تکمیل شد)*
- **شورتکات‌های سراسری قابل شخصی‌سازی:** پیاده‌سازی با `Carbon.HIToolbox` (`RegisterEventHotKey`) همراه با تشخیص تداخل و اعتبارسنجی محدودیت `⌥⇧` در macOS 15+.
- **بخش Settings ماژولار:** General، Shortcuts، Appearance & Layout، Privacy Shield، Storage & Resources، Backup & Export، Accessibility و Context Auto-Rules.
- **دسترسی‌پذیری و ناوبری ۱۰۰٪ کیبوردی:** ناوبری کامل کیبوردی، مقیاس فونت، `accessibilityReduceMotion` سراسری، VoiceOver روی نماها از جمله Clip Map و پشتیبانی کامل فارسی/RTL.
- **ممیزی امنیت و پایداری (فازهای ۱ تا ۳):** پاک‌سازی کامل اسرار در Paste Sequence، احراز هویت Fail-Closed، محافظت Path Traversal در BlobStore، اسکن ۶۴ کیلوبایتی/چندخطی اسرار، مجوز فایل‌های `0600`/`0700`، بازیابی اتمی بکاپ رمزنگاری‌شده AES-GCM، خروج کامل `materializeClip` از MainActor، پیست غیرمسدودکننده بلاب‌ها و هم‌ترازی `NSServices`.

## فاز ۶ — تجربه منوبار پریمیوم، پروفایلینگ منابع و آماده‌سازی Mac App Store *(در حال اجرا)*
- **تجربه منوبار پریمیوم (Menu Bar HUD):** *(تکمیل شد)* پاپ‌آپ ماژولار و سریع در منوبار با آیکون مونوکروم اختصاصی PasteArc (`isTemplate = true`)، جستجوی سراسری روی کل تاریخچه، وضعیت سپر حریم خصوصی و کنترل صف پیست.
- **پروفایلینگ با Instruments:** *(باقی‌مانده)* اندازه‌گیری میدانی CPU در حالت بیکار (< ۰.۳٪)، سقف RAM (< ۶۰–۹۰ مگابایت) و زمان باز شدن پنل (< ۵۰ میلی‌ثانیه).
- **انتشار Mac App Store:** *(باقی‌مانده)* تست نهایی بیلد Sandbox (`Scripts/bundle_appstore.sh`)، پیکربندی StoreKit 2 برای خرید یک‌باره مادام‌العمر و ارسال Archive نهایی.
