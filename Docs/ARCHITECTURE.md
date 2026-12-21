# معماری فنی PasteArc (Technical Architecture)

- **آخرین به‌روزرسانی:** 2026-12-21
- **هدف:** تعریف معماری ۱۱ماژوله Swift 6، گراف وابستگی غیرچرخه‌ای (DAG)، درگاه‌های یکتا (Single Authoritative Gateways) و قوانین ضد‌رگرسیون برای هر دو کانال **Direct Distribution** (`-DDIRECT_DISTRIBUTION` + Hardened Runtime + Sparkle 2.11.0) و **Mac App Store** (App Sandbox منطبق با قانون 2.4.5).

## ۱. گراف وابستگی ۱۱ ماژول (Strict Acyclic DAG)

```text
                       ┌──────────────────┐
                       │   PasteArcApp    │  (@MainActor UI, Coordinator, NSPanels)
                       └────────┬─────────┘
         ┌──────────────────────┼──────────────────────┐
         ▼                      ▼                      ▼
 ┌────────────────┐     ┌──────────────┐       ┌──────────────┐
 │PlatformServices│────▶│   AppCore    │       │ DesignSystem │ (Zero domain deps)
 └───────┬────────┘     └──────┬───────┘       └──────────────┘
         │    ┌─────────┬──────┴──────┬───────────┐
         ▼    ▼         ▼             ▼           ▼
 ┌────────────┐ ┌──────────┐ ┌─────────────┐ ┌───────────┐ ┌──────────────┐
 │Clipboard   │ │Storage   │ │Content      │ │Paste      │ │PrivacyShield │
 │Engine      │ │Engine    │ │Intelligence │ │Dispatch   │ │(RAM-Only)    │
 └─────┬──────┘ └────┬─────┘ └──────┬──────┘ └─────┬─────┘ └──────┬───────┘
       └─────────────┴──────────────┼──────────────┴──────────────┘
                                    ▼
                             ┌────────────┐
                             │ CoreModels │  (Pure Sendable Value Types)
                             └────────────┘

  [PasteArcReliabilityVerifier] -> تست مستقیم تمام ۹ ماژول هسته (۲۰ سوئیت، ۶۰۲ آزمون)
```

## ۲. مسئولیت تک‌گانه هر ماژول (SRP)
1. **CoreModels:** مدل‌های داده خالص (`ClipItem`, `Pinboard`, `RetentionPolicy`, `AirClipConfiguration`, `FinderCutPolicy`, `ContextPasteRule`) بدون هیچ وابستگی به AppKit، SwiftUI یا SQLite.
2. **PrivacyShield:** فیلترهای حریم خصوصی (`ConcealedType`, `TransientType`)، لیست استثنای اپ‌ها و تشخیص آفلاین الگوهای حساس (JWT، API Key، کارت بانکی، OTP، IBAN) با نگهداری RAM-Only.
3. **StorageEngine:** قرارداد `ClipStoring`، موتور SQLite WAL + FTS5، ذخیره‌سازی Content-Addressed با SHA-256، پشتیبان رمزنگاری‌شده `AES-256-GCM`، عملیات اتمی سطل زباله، سهمیه دیسک و پاک‌سازی یتیم‌ها (Orphan GC).
4. **ClipboardEngine:** پایش کم‌مصرف و تطبیقی `NSPasteboard.changeCount` (با مدیریت ریست شمارنده در macOS 26/27) و استخراج چندتایی `NSPasteboardItem`.
5. **ContentIntelligence:** تحلیل آفلاین محتوا (رنگ Hex/RGB/OKLCH، پاک‌سازی ردیابی لینک، فرمت JSON/SQL/کد، Apple Vision OCR، استناددهی علمی و PRISMA 2020، تشخیص Timestamp، جستجوی فازی چندزبانه و ادغام هوشمند).
6. **PasteDispatch:** پروتکل `PasteDispatching` و `PasteboardWriting` برای جداسازی استراتژی پیست، برچسب‌گذاری قطعی `com.pastearc.internal` / `TransientType` و پروفایل زمان‌بندی ۵سطحی سازگاری اپ‌ها.
7. **AppCore:** هسته هماهنگی مستقل از پنجره‌های AppKit شامل `SurfaceArbitrator`، `TargetAppTracker`، `FocusHandoffEngine`، `PasteboardCoordinator`، `ClipProjectionCache`، `AirClipManagerCore`، `RevolverStateMachine`، `ShakeWheelStateMachine`، `SelectionAndPasteDecisionCore`، `CollectionFilterAndNavigationCore`، `CoordinatorPolicyCore` و `StageGeometryCore`.
8. **DesignSystem:** توکن‌های بصری (فواصل 4pt/8pt، گوشه‌های هم‌مرکز، تایپوگرافی پویا، پالت WCAG AA/AAA، متریال شرطی Liquid Glass) بدون هیچ وابستگی به منطق دامنه.
9. **PlatformServices:** سرویس‌های macOS مستقل از UI اصلی (هندسه نمایشگرها، تبدیل فایل‌ها، تشخیص خطا بدون PII، Spotlight، Quick Look، Keychain، BiometricAuth و DeepLink).
10. **PasteArcApp:** لایه پنجره‌ها و SwiftUI/AppKit (`AppCoordinator`، Main Stage، Revolver + Inline Hook، Shake Wheel، Finder Cut، Pin to Air، Paste Sequence، Menu Bar و Settings).
11. **PasteArcReliabilityVerifier:** اجراکننده مستقل آزمون‌های پایداری، آشوب، تداخل بین‌فیچری و بنچمارک استرس ۱۰٬۰۰۰ کلیپ (اجراپذیر با CommandLineTools و Xcode).

## ۳. درگاه‌های یکتا و قوانین ضد‌رگرسیون (Coupling Ratchet)
برای جلوگیری از تداخل بین فیچرها در توسعه‌های بعدی، گیت کیفیت `Scripts/verify_all.sh` قوانین زیر را به‌طور خودکار بررسی می‌کند:
- **قانون `AppCore`-First و سقف رشد کنترلرها:** هر منطق تصمیم‌گیری، هندسه یا ماشین‌حالت جدید باید در `Sources/AppCore` (بدون وابستگی به `NSWindow`/`NSPanel`) نوشته و در `ReliabilityVerifier` تست شود؛ چهار کنترلر اصلی دارای سقف خط قفل‌شده در `Scripts/verify_all.sh` هستند (`AppCoordinator.swift <= 890`، `FloatingPanelController.swift <= 320`، `RadialMorphPanelController.swift <= 500`، `InlineGhostPanelController.swift <= 425`).
- **درگاه یکتای سطوح (`SurfaceArbitrator.shared`):** هر پنل یا پنجره شناور باید مالکیت و بستن سطوح متعارض را صرفاً از طریق `SurfaceArbitrator.shared` هماهنگ کند.
- **درگاه یکتای فوکوس (`TargetAppTracker.shared` + `FocusHandoffEngine`):** اضافه کردن ناظر پراکنده جدید روی `NSWorkspace.didActivateApplicationNotification` (سقف: ۴) یا `CGEvent.tapCreate` (سقف: ۲) در `PasteArcApp` مسدود است.
- **درگاه یکتای کلیپ‌بورد (`PasteboardCoordinator.shared` / `SandboxPasteDispatcher`):** نوشتن مستقیم روی `NSPasteboard.general` در `PasteArcApp` ممنوع است تا مارکر `com.pastearc.internal` و `TransientType` هرگز حذف نشود.

## ۴. قوانین همزمانی و کارایی (Swift 6 Strict Concurrency)
- تمامی مدل‌های عبوری بین ماژول‌ها `Sendable` و Value Type هستند (`ExistentialAny` روی تمام تارگت‌ها فعال است).
- تمام عملیات I/O، هشینگ، SQLite و OCR داخل `actor`ها و خارج از Main Thread اجرا می‌شوند.
- `@MainActor` منحصراً به لایه UI، کنترلرهای پنجره و هماهنگ‌کننده‌های وضعیت محدود است.
- در بیلد MAS هیچ مجوز شبکه‌ای (`com.apple.security.network.client`) در Entitlements وجود ندارد؛ در بیلد Direct Distribution شبکه منحصراً در صورت فعال‌سازی دستی `SUFeedURL` توسط Sparkle استفاده می‌شود.
