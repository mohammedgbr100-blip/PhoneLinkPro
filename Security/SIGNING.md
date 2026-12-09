# التوقيع الرقمي — PhoneLink Pro (SEC-02، مُحدَّث في تدقيق v1.2.1)

<div dir="rtl">

## الحالة الحالية — بصراحة

**لا توجد شهادة Authenticode حقيقية بعد.** خط الإصدار جاهز ومُختبَر كاملاً، لكن مخرجاته تُوسم
`-UNSIGNED` (بلا هوية) أو `-TESTSIGNED` (شهادة اختبار) مع ملف `NOT-FOR-PUBLIC-RELEASE.txt`، ولا
تُعدّ أي نسخة قابلة للنشر العام قبل التوقيع بشهادة موثوقة — **إلا بقرار صريح من صاحب المشروع**
(انظر «النشر دون توقيع» أدناه). اختيار الشهادة وشراؤها قرار صاحب المشروع — الخيارات ومزاياها وقيودها
في `Security\DISTRIBUTION-SECURITY.md` (القسم 3).

## النشر دون توقيع — قرار صاحب المشروع (2026-12-10، للإصدار v1.2.1)

قرّر صاحب المشروع نشر v1.2.1 **دون توقيع** إلى أن تتوفّر شهادة. يتمّ ذلك فقط بالمفتاح الصريح:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File release.ps1 -AllowUnsignedRelease
```

- القواعد في `ReleasePolicy.ps1` ومُختبرة سلوكياً في `ReleasePolicyTests`: المفتاح يجعل النسخة
  **غير الموقّعة** فقط قابلة للنشر؛ لا يجعل نسخة **شهادة الاختبار** قابلة للنشر أبداً، ولا يتجاوز أي
  عائق ترخيص. البيان `release-manifest` يسجّل `signature: none` و`unsignedReleaseApproved: true`.
- ما يراه المستخدم: SmartScreen يعرض «Windows protected your PC / ناشر غير معروف» عند تشغيل المثبّت
  المنزَّل من الإنترنت حتى يكتسب الملف سمعة. **لا نطلب من المستخدم تعطيل SmartScreen أو Defender**؛ ننشر
  بصمة SHA-256 بجانب الملف ليتحقق منها، والمستخدم يقرّر «Run anyway» بنفسه.
- كل إصدار غير موقّع يبدأ سمعته من الصفر لأن بصمته تتغيّر؛ التوقيع بهوية ثابتة يبقى الحل الدائم.

## لماذا التوقيع؟

بدونه يظهر تحذير **SmartScreen** عند تشغيل المثبّت، ولا يستطيع المستخدم التحقق من هوية الناشر ولا من
سلامة الملف. سمعة SmartScreen تتراكم على **هوية الناشر** — لذا تُستخدم الهوية نفسها لكل إصدار.
ملاحظة: شهادات EV **لم تعد** تمنح ثقة فورية في SmartScreen (منذ 2024).

## الإعداد الآمن (لا أسرار في المستودع أبداً)

كل الإعداد من **متغيّرات البيئة** حصراً، ويقرؤها `Security\sign.ps1`:

| المتغيّر | الاستخدام |
|---|---|
| `PLP_SIGN_MODE` | `store` (مخزن ويندوز/توكن) أو `pfx` (ملف خارجي) أو `test` (شهادة اختبار) — غير مضبوط = بدون توقيع |
| `PLP_SIGN_THUMBPRINT` | بصمة الشهادة في `CurrentUser\My` (مع `store`) |
| `PLP_SIGN_PFX_PATH` | مسار ملف `.pfx` **خارج المستودع** (مع `pfx` و`test`) |
| `PLP_SIGN_PFX_PASSWORD` | كلمة المرور — متغيّر بيئة أو سرّ CI فقط |
| `PLP_SIGN_TSA` | خادم ختم زمني RFC 3161 (افتراضياً DigiCert) |

قواعد صارمة:
- **يُمنع** وضع كلمة المرور أو المسار داخل أي ملف مُتتبَّع، و**يُمنع** إيداع `.pfx`/`.p12`/`.pem`/`.key`.
- السكربت لا يطبع كلمة المرور ولا يكتبها إلى قرص، ولا تمرّ في سطر أوامر ISCC.
- يُوقَّع فقط ما كتبناه: `PhoneLinkPro.exe`، `PhoneLinkPro.dll`، المثبّت، ومُزيله. ملفات المحرّك
  (scrcpy/adb/FFmpeg/SDL…) ووقت تشغيل .NET تبقى بتواقيع ناشريها الأصليين أو بلا توقيع كما نُشرت.

## الترتيب (يتولاه `release.ps1`)

1. توقيع `PhoneLinkPro.exe` و`PhoneLinkPro.dll` في مخرجات النشر والتحقق منهما؛
2. بناء المثبّت عبر `installer\build-installer.ps1`: عند ضبط هوية يُمرَّر لـ ISCC التعريف `PlpSign`
   وأداة `plpsign` (= `sign.ps1 -AsInnoSignTool`)، فيوقّع ISCC **مُزيل التثبيت** قبل تضمينه ثم
   **ملف Setup** نفسه؛ أي فشل توقيع يُفشل البناء ولا يرجع إلى نسخة غير موقّعة؛
3. `sign.ps1 -VerifyOnly` على المثبّت: الموقّع هو الهوية المضبوطة، ويوجد ختم زمني، والتوقيع موثوق
   (`signtool verify /pa`)؛
4. ثم حساب بصمات SHA-256 — لا يُعدَّل أي ملف بعد توقيعه.

كل توقيع: `signtool sign /fd sha256 /tr <TSA> /td sha256`.

رموز خروج `sign.ps1`: `0` موقّع وموثوق · `3` موقّع بشهادة اختبار (سليم لكن غير موثوق عمداً) ·
`2` بلا هوية · `1` فشل.

## اختبار الخط كاملاً بلا شراء شهادة

```powershell
$t = powershell -NoProfile -File Security\new-test-signing-cert.ps1 -OutDir $env:TEMP\plp-test-sign | ConvertFrom-Json
$env:PLP_SIGN_MODE = 'test'; $env:PLP_SIGN_PFX_PATH = $t.PfxPath
powershell -NoProfile -ExecutionPolicy Bypass -File release.ps1
```

الشهادة تُولَّد في الذاكرة، صالحة يوماً واحداً، ذاتية التوقيع، **ولا تُضاف إلى أي مخزن شهادات ولا
تُغيّر أي إعداد ثقة**. لذلك لا تزيل تحذير SmartScreen أبداً، والناتج يُوسم `-TESTSIGNED`. يشغّل CI
هذا المسار نفسه في كل تشغيل. (حلّ محلّ `make-test-cert.bat` القديم الذي كان يضيف شهادة إلى المخزن.)

## عند الحصول على شهادة حقيقية

- **store/توكن:** `PLP_SIGN_MODE=store` + `PLP_SIGN_THUMBPRINT=<البصمة>`.
- **PFX:** `PLP_SIGN_MODE=pfx` + `PLP_SIGN_PFX_PATH` + `PLP_SIGN_PFX_PASSWORD` (من سرّ، لا من ملف).
- **Microsoft Artifact Signing:** يعمل مع SignTool عبر `/dlib` و`/dmdf` (خادم الختم
  `http://timestamp.acs.microsoft.com`)؛ يُضاف وضع خاص به في `sign.ps1` عند اعتماد هذا الخيار.
- **SignPath Foundation:** التوقيع يتم في خدمتهم بعد بناء آلي من GitHub Actions وموافقة يدوية؛ يتطلب
  workflow إصدار مخصّصاً عند اعتماد هذا الخيار.

</div>
