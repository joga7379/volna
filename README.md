# АбоМьюзик

Музыкальный плеер для iPhone на SwiftUI:

- **Каталоги:** Audius (независимые артисты, хип-хоп, электроника, биты) и Jamendo (музыка под Creative Commons), плюс свои файлы.
- **Плеер:** фоновое воспроизведение, экран блокировки, AirPods, очередь, перемешивание, повтор, радио из похожих треков после конца очереди.
- **Медиатека:** избранное, плейлисты, недавнее, офлайн (если артист разрешил скачивание), импорт MP3, M4A, WAV, FLAC из «Файлов».
- **Ассистент:** чат и голос (русский). Сам ищет, включает, собирает сеты и плейлисты. Работает через Claude или OpenAI, ключ вводится в настройках приложения.

## Сборка

Каждый push в `main` запускает GitHub Actions:

1. **Проверка компиляции.** Работает всегда, секреты не нужны.
2. **Сборка IPA.** Подписывает автоматически через API-ключ App Store Connect, сохраняет IPA в артефактах запуска и отправляет сборку в TestFlight.

Вручную: вкладка **Actions** → **Build IPA → TestFlight** → **Run workflow**.

## Разовая настройка

### 1. Apple Developer

1. [developer.apple.com](https://developer.apple.com/account/resources/identifiers/list) → **Identifiers** → **+** → **App IDs** → **App**. Bundle ID, например, `com.joga7379.abomusic`.
2. [App Store Connect](https://appstoreconnect.apple.com) → **Apps** → **+** → **New App**: платформа iOS, имя «АбоМьюзик» (или другое, если занято), выбери этот Bundle ID, SKU любой.
3. **Users and Access** → **Integrations** → **App Store Connect API** → **Team Keys** → **+**: роль **Admin** (нужна, чтобы Xcode мог сам выпустить сертификат и профиль). Скачай `.p8`, это можно сделать **только один раз**. Запиши **Key ID** и **Issuer ID**.
4. **Team ID** смотри в [Membership](https://developer.apple.com/account#MembershipDetailsCard).

### 2. Секреты GitHub

Репозиторий → **Settings** → **Secrets and variables** → **Actions** → **New repository secret**:

| Имя | Значение |
|---|---|
| `BUNDLE_ID` | `com.joga7379.abomusic` (тот же, что в шаге 1) |
| `TEAM_ID` | 10 символов из Membership |
| `ASC_KEY_ID` | Key ID ключа |
| `ASC_ISSUER_ID` | Issuer ID (UUID над списком ключей) |
| `ASC_KEY_P8` | всё содержимое файла `.p8`, включая строки `-----BEGIN/END PRIVATE KEY-----` |

После этого: **Actions** → **Run workflow**. Через 10–15 минут сборка появится в App Store Connect → TestFlight. Добавь себя во внутренние тестировщики (**Internal Testing**), и она придёт в приложение TestFlight на iPhone.

## Ключи внутри приложения

Вкладка **Ещё**:
- **Ключ API** для ассистента (Anthropic или OpenAI).
- **Jamendo client_id.** Бесплатный, бери на [devportal.jamendo.com](https://devportal.jamendo.com). Пока его нет, работает тестовый ключ.

Ключи хранятся только в Keychain на телефоне.

## Локальная разработка (Mac)

```bash
brew install xcodegen
BUNDLE_ID=com.joga7379.abomusic TEAM_ID=XXXXXXXXXX xcodegen generate
open AboMusic.xcodeproj
```
