# SIPL

Компактный нативный SIP-софтфон для macOS с русским интерфейсом. Внутри — проверенное SIP-ядро [baresip](https://github.com/baresip/baresip), снаружи — SwiftUI-приложение, рассчитанное на работу оператора: быстрый приём и набор, история, заметки, напоминания перезвонить.

*English summary is [below](#english).*

## Возможности

**Звонки**
- входящие и исходящие аудиозвонки, кодеки G.711 (PCMA/PCMU);
- автоприём с задержкой и ограничение времени дозвона;
- выключение микрофона, DTMF-клавиатура (RFC 2833 или SIP INFO);
- индикатор качества связи: задержка, джиттер, потери пакетов;
- живая волна по реальному уровню звука разговора;
- перехват ссылок `tel:` и `sipl:` — звонок одним кликом из браузера или CRM.

**Работа с абонентами**
- локальная история звонков и карточки абонентов в SQLite;
- поиск по имени, номеру и заметке;
- заметки к разговору с автосохранением;
- быстрый набор с закреплением частых номеров;
- напоминания перезвонить с системными уведомлениями.

**Линия и надёжность**
- регистрация на любой SIP-АТС (проверялось с Asterisk), UDP/TCP/TLS, исходящий proxy, STUN;
- автоматическое переподключение при потере сети и сбоях регистрации;
- настройки применяются после разговора, а не обрывают его;
- приём текстовых SIP MESSAGE от АТС;
- журнал диагностики без паролей и номеров телефонов.

**Интерфейс**
- одно вертикальное окно, светлая и тёмная темы, значок в строке меню;
- выбор системных или конкретных аудиоустройств, громкость вызова и микрофона;
- запуск вместе с macOS;
- пароль SIP хранится в Связке ключей macOS.

## Требования

- macOS 14 Sonoma или новее, Apple Silicon или Intel;
- Xcode 26 или Command Line Tools со Swift 6.2+ (`xcode-select --install`);
- [Homebrew](https://brew.sh) и baresip из него.

## Сборка

```bash
brew install baresip
git clone <адрес этого репозитория>
cd SIPL
./Scripts/build-app.sh
open dist/SIPL.app
```

Скрипт собирает приложение в режиме release, компилирует модуль `sipl_audio_tap` (передаёт приложению спектр звука для волны), копирует baresip с нужными модулями и все библиотеки Homebrew внутрь `SIPL.app` и подписывает бандл ad-hoc-подписью. Готовое приложение не зависит от Homebrew и переносится на другой Mac копированием.

Чтобы установить: перетащите `dist/SIPL.app` в «Программы». Приложение не нотариально заверено, поэтому при первом запуске macOS может его заблокировать: откройте его через контекстное меню → «Открыть» или снимите карантин:

```bash
xattr -dr com.apple.quarantine /Applications/SIPL.app
```

Имя бандла можно изменить, чтобы держать рядом тестовую сборку: `./Scripts/build-app.sh SIPL-test` даст `dist/SIPL-test.app`.

## Первая настройка

Откройте «Настройки» и заполните раздел «Учётная запись SIP»:

| Поле | Что указать |
|---|---|
| SIP-сервер | адрес АТС, например `pbx.example.com` |
| Домен | если отличается от сервера |
| Порт, транспорт | обычно `5060` и UDP |
| Логин, Authentication ID | номер или имя учётной записи; Auth ID — если АТС требует отдельный |
| Пароль | сохраняется в Связке ключей |

В расширенных параметрах есть исходящий proxy, STUN-сервер и режим DTMF. Кнопка «Сохранить и подключить» регистрирует линию и показывает точный ответ АТС, если что-то не так.

### Префикс набора

Раздел «Набор номера» → «Префикс» — то, что добавляется к номерам без кода страны. Например, для Украины `+38`:

| Введено или пришло от АТС | Набирается |
|---|---|
| `050 123 45 67`, `(050) 123-45-67` | `+380501234567` |
| `380501234567`, `00380501234567`, `+380501234567` | `+380501234567` |
| `+48 123 456 789` | `+48123456789` |
| `105`, `*100#`, `sip:1001@pbx` | как есть — внутренние и служебные номера |

Префикс добавляется только к номерам от 7 цифр. Если поле пустое, номера набираются без изменений.

### Метки линий АТС

Некоторые АТС ставят перед номером входящего название линии или очереди: `Sales-380501234567`. SIPL показывает метку («SALES») в звонке и истории, а при обратном звонке набирает только номер.

### Свои мелодии

В комплекте четыре спокойных сигнала: входящий звонок, ответ, завершение и системное сообщение. Чтобы поставить свою мелодию, нажмите «Открыть папку» в разделе звуков и положите туда файлы `wav`, `aiff`, `caf`, `m4a` или `mp3`. Они появятся во всех списках выбора звуков; имя файла становится названием мелодии (`my_ringtone.wav` → «my ringtone»). Если выбранный файл удалить, SIPL вернётся к встроенному сигналу.

Папка: `~/Library/Application Support/SIPL/Sounds`.

## Горячие клавиши

| Клавиши | Действие |
|---|---|
| Enter | позвонить на набранный номер, принять входящий или завершить звонок (когда окно SIPL активно) |
| M | выключить или включить микрофон во время разговора |
| ⌥⌘K | принять или завершить звонок из любого приложения |

## Где хранятся данные

| Что | Где |
|---|---|
| история, абоненты, напоминания | `~/Library/Application Support/SIPL/sipl.sqlite3` |
| конфигурация SIP-ядра | `~/Library/Application Support/SIPL/SIPEngine/` |
| свои мелодии | `~/Library/Application Support/SIPL/Sounds/` |
| пароль SIP | Связка ключей, служба `ru.sipl.mac` |
| журнал диагностики | `~/Library/Logs/SIPL/sip-events.jsonl` |

Журнал диагностики нужен для разбора проблем со связью: в нём события регистрации и звонков, ответы АТС. Пароли и номера телефонов в журнал не попадают.

## Устройство

```
SwiftUI (MainView, CallPanelView, SettingsView…)
        │
AppModel ─── CallCoordinator          состояние линии и звонка
        │
SIPEngine (протокол) ← SIPCoreService  запуск baresip, команды и события
        │                    ├─ CtrlTcpProtocol    кадры ctrl_tcp и разбор событий
        │                    ├─ EngineConfigWriter конфигурация ядра и учётной записи
        │                    └─ AudioSpectrumReceiver  спектр звука по UDP
        │
baresip (отдельный процесс) ── ctrl_tcp на 127.0.0.1:54444
        └─ sipl_audio_tap.so — модуль, отдающий спектр на 127.0.0.1:54445
```

- Приложение запускает baresip отдельным процессом и управляет им через модуль `ctrl_tcp` только на localhost.
- `SIPEngine` — протокол, поэтому логику звонков можно проверять тестами без настоящей АТС.
- История и абоненты — SQLite без сторонних зависимостей (`DatabaseService`). Если запись не удалась, данные остаются в очереди, и приложение предупреждает об этом при выходе.
- Правила нормализации номеров — в `PhoneNumber.swift`.

## Тесты

```bash
swift test
```

Тесты не требуют baresip и сети: они проверяют разбор протокола ядра, нормализацию номеров, сценарии звонков на тестовом движке, переподключение, сохранение данных и настройки.

## Ограничения

- одна учётная запись и один звонок одновременно (второй входящий получает «занято»);
- только аудио, кодеки G.711;
- интерфейс только на русском;
- нет нотариального заверения — см. раздел «Сборка».

## Лицензия

SIPL распространяется по лицензии [MIT](LICENSE).

В собранное приложение входят сторонние компоненты со своими лицензиями (тексты лицензий копируются в бандл скриптом сборки):
- [baresip](https://github.com/baresip/baresip) и [libre](https://github.com/baresip/re) — BSD-3-Clause;
- [OpenSSL](https://www.openssl.org) — Apache-2.0.

---

## English

SIPL is a compact native SIP softphone for macOS (Russian UI) built with SwiftUI on top of the [baresip](https://github.com/baresip/baresip) SIP engine. It is designed for operators who take many calls: one-window UI, call history, contact notes, callback reminders, quick dial, `tel:` link handling, auto-answer, a global hotkey (⌥⌘K) and automatic reconnection.

**Requirements:** macOS 14+, Swift 6.2+ (Xcode 26 or Command Line Tools), Homebrew.

**Build:**

```bash
brew install baresip
./Scripts/build-app.sh
open dist/SIPL.app
```

The script builds the app, compiles the `sipl_audio_tap` baresip module, and embeds baresip with all its Homebrew libraries into a self-contained, ad-hoc signed `SIPL.app`. The app is not notarized; remove the quarantine flag with `xattr -dr com.apple.quarantine /Applications/SIPL.app` if macOS blocks it.

**Dial prefix:** Settings → «Набор номера» → «Префикс» is prepended to numbers of 7+ digits without a country code (e.g. `+38`: `050…` → `+38050…`). Extensions and service codes are dialed as-is.

**Custom sounds:** drop `wav`/`aiff`/`caf`/`m4a`/`mp3` files into `~/Library/Application Support/SIPL/Sounds` (Settings → «Открыть папку»); they appear in every sound picker.

**Tests:** `swift test` (no baresip or network required).

**License:** MIT. Bundled third-party components: baresip and libre (BSD-3-Clause), OpenSSL (Apache-2.0).
