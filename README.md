# AxionOS для Xiaomi Creek — сборка в GitHub Actions

Репозиторий для автоматической сборки **AxionOS** для **Xiaomi Creek** (Redmi 15 4G / POCO M7 4G) на GitHub Actions. Ветка AxionOS выбирается при запуске workflow (по умолчанию `lineage-23.2`, Android 16).

Workflow поддерживает две сборки:

- `vanilla` — без Google-сервисов (`axion creek <build_type> va`)
- `gapps` — с Google-сервисами (`axion creek <build_type> gms`)

## Что делает пайплайн

1. Агрессивно очищает диск раннера, создаёт swap при необходимости и проверяет свободное место.
2. Устанавливает зависимости сборки AOSP и `repo`.
3. Делает `repo init`/`repo sync` AxionOS (`https://github.com/AxionAOSP/android.git`, выбранная ветка) и применяет `local_manifest.xml` с проектами Creek.
4. Устанавливает ключи подписи в `vendor/lineage-priv/keys` и добавляет mainline sepolicy-сертификаты в `keys.mk`.
5. Патчит `TARGET_DISABLE_EPPE := true` в `device/xiaomi/creek/lineage_creek.mk`.
6. Собирает ROM через `axion creek <build_type> <va|gms>` и `ax -br`.
7. Находит готовый ZIP и `recovery.img`, автоматически публикует их на **Gofile**, опционально загружает на PixelDrain, отправляет уведомления в Telegram и (опционально) создаёт GitHub Release.

## Очистка диска на бесплатном `ubuntu-latest`

Скрипт `scripts/prepare_runner.sh` удаляет с GitHub-hosted раннера всё, что не нужно для сборки AOSP:

- Android SDK/NDK, .NET, Swift, Haskell/ghcup, hosted toolcache;
- Azure CLI, AWS CLI, Google Cloud SDK, PowerShell, pipx, лишние LLVM/Clang;
- Docker/containerd-хранилище, apt-кэши, документацию и локали;
- пользовательские кэши Rust/Cargo, nvm/npm, Gradle, Android и т.п.

На `ubuntu-latest` это освобождает порядка **40+ ГиБ** — свободным становится примерно **130–134 ГиБ** из ~145 ГиБ диска.

> ⚠️ Честное ограничение: полная сборка AOSP 16 обычно требует **250–400 ГиБ** (сам checkout ~90–100 ГиБ, `out/` ещё ~100+ ГиБ), 32+ ГиБ RAM и заметно больше 6 часов на 4 vCPU. Поэтому стандартный бесплатный `ubuntu-latest` не подходит для надёжной сборки; его диск не проходит заданную по умолчанию предварительную проверку.

Значение `min_free_gb` по умолчанию — **250 ГиБ**, поэтому стандартный `ubuntu-latest` остановится на предварительной проверке с объяснением, а не потеряет связь во время sync/build из-за нехватки места. `min_free_gb=0` отключает проверку, но не добавляет место. Для реальной стабильной сборки нужен runner с диском 300+ ГБ и достаточной RAM; поле `runner` позволяет указать label большего или self-hosted runner.

## Публикация на Gofile (автоматически)

Публикация на **Gofile** включена всегда и **не требует секретов**:

- скрипт создаёт гостевой аккаунт через `https://api.gofile.io/accounts`;
- загружает ZIP и `recovery.img` в одну папку на выбранном сервере Gofile;
- ссылка на папку (`https://gofile.io/d/...`) доступна:
  - в логе шага сборки (`ALL DONE: ... GOFILE=...`);
  - в outputs шага `build` (`gofile_url`);
  - в Telegram-сообщении о готовой сборке;
  - в заметках GitHub Release, если включён `create_release`.

Ошибки Gofile не роняют уже собранную сборку — в лог пишется предупреждение, а остальные ссылки (PixelDrain/Release) остаются доступны.

Гостевые ссылки Gofile временные: не стоит использовать их как единственное долгосрочное хранилище. Если нужен свой аккаунт Gofile, задайте secret `GOFILE_TOKEN` и переменную/секрет `GOFILE_FOLDER_ID` (ID корневой папки аккаунта) — тогда загрузка пойдёт в вашу папку. При необходимости сервер можно зафиксировать переменной `GOFILE_SERVER`.

## Настройка секретов

Откройте `Settings → Secrets and variables → Actions` и добавьте secrets:

| Secret / Variable | Обязателен | Назначение |
|---|---|---|
| `TG_TOKEN` | нет | Токен Telegram-бота от `@BotFather` (можно с префиксом `bot`) |
| `TG_CHAT` | нет | ID чата/канала/группы для уведомлений |
| `PIXELDRAIN` | нет | API-ключ PixelDrain для загрузки ROM и `recovery.img` |
| `GOFILE_TOKEN` | нет | Токен своего аккаунта Gofile (нужен вместе с `GOFILE_FOLDER_ID`; иначе используется гостевой аккаунт) |
| `GOFILE_FOLDER_ID` | нет | ID корневой папки своего аккаунта Gofile (secret или variable) |
| `GOFILE_SERVER` | нет | Variable: переопределить сервер загрузки Gofile |
| `SIGNING_KEYS_B64` | нет | Свои ключи подписи: `base64` от `tar.gz` содержимого `vendor/lineage-priv/keys` |

Если `TG_TOKEN`/`TG_CHAT` не заданы — Telegram-уведомления просто пропускаются. Если не задан `PIXELDRAIN` — сборка продолжится, а ссылки останутся на Gofile (или в GitHub Release). Если не задан `SIGNING_KEYS_B64` — используются публичные ключи из `saroj-nokia/keys-for-lineage20` (ветка `main`).

Удобно задать через GitHub CLI:

```bash
gh secret set TG_TOKEN
gh secret set TG_CHAT
gh secret set PIXELDRAIN
```

Свои ключи подписи можно упаковать так:

```bash
tar -C /path/to/vendor/lineage-priv/keys -czf - . | base64 -w0 | gh secret set SIGNING_KEYS_B64
```

Скрипт при распаковке понимает и архив с корнем `lineage-priv/keys/...`, и архив с файлами ключей в корне.

Опционально можно создать Variables (`Settings → Secrets and variables → Actions → Variables`): `BUILD_USERNAME`, `BUILD_HOSTNAME`, `GIT_USERNAME`, `GIT_EMAIL`.

## Как запустить сборку

GitHub → вкладка **Actions** → **Build AxionOS for Creek** → **Run workflow**.

Параметры запуска:

| Параметр | По умолчанию | Описание |
|---|---|---|
| `rom_branch` | `lineage-23.2` | Ветка AxionOS: `lineage-23.2`, `lineage-23.1`, `lineage-23.0`, `lineage-24.0`, `lineage-22.2`, `lineage-22.1` |
| `variant` | `both` | `both` (vanilla + gapps), `vanilla` или `gapps` |
| `build_type` | `userdebug` | `userdebug`, `user` или `eng` |
| `runner` | `ubuntu-latest` | Метка раннера: `ubuntu-latest`, другой label или `self-hosted` |
| `min_free_gb` | `250` | Минимум свободного места (GiB); `0` отключить проверку (не рекомендуется) |
| `swap_gb` | `0` | Размер необязательного swap-файла (GiB), создаётся при RAM < 28 ГБ |
| `create_release` | `false` | Создать GitHub Release с ZIP и `recovery.img` (лимит 2 ГиБ на файл) |

Пример запуска через CLI:

```bash
gh workflow run "Build AxionOS for Creek" \
  -f rom_branch=lineage-23.2 \
  -f variant=gapps \
  -f build_type=userdebug \
  -f runner=ubuntu-latest

gh run watch
```

При `variant=both` запускаются два параллельных job'а матрицы — `vanilla` и `gapps` (каждый на своём чистом раннере).

## Структура репозитория

```text
.github/workflows/build.yml   # GitHub Actions workflow (workflow_dispatch)
local_manifest.xml            # Creek-проекты поверх манифеста AxionOS
scripts/prepare_runner.sh     # агрессивная очистка диска, swap, проверка места
scripts/install_deps.sh       # пакеты сборки + repo
scripts/build.sh              # sync, ключи, патчи, сборка, Gofile/PixelDrain, Telegram
```

## Источники

- AxionOS: <https://github.com/AxionAOSP/android> (ветка выбирается параметром `rom_branch`, по умолчанию `lineage-23.2`)
- Device tree: <https://github.com/XiaomiCreek/android_device_xiaomi_creek> (ветка `cnb`)
- Остальные Creek-репозитории: <https://github.com/XiaomiCreek> (device/vendor/camera/sepolicy/hardware/kernel)
- Оригинальные скрипты-референс: <https://github.com/nuruszama/build_scripts>

`local_manifest.xml` содержит только проекты, специфичные для Creek; базовая часть Android/Axion приходит из манифеста AxionOS.

## Ограничения

- Таймаут job'а — 6 часов (`timeout-minutes: 360`), это лимит GitHub-hosted раннеров. На 4 vCPU сборка AOSP 16 с большой вероятностью не уложится.
- Бесплатный раннер имеет ~145 ГиБ диска; после очистки доступно ~130–134 ГиБ, чего может не хватить для полного AOSP 16.
- GitHub-hosted раннеры эфемерны: каждый запуск — чистая сборка с нуля. GitHub Release ограничен 2 ГиБ на ассет; большие ROM лучше публиковать через Gofile/PixelDrain. Для `create_release` на self-hosted раннере должен быть установлен `gh` CLI (на GitHub-hosted он уже есть).
- Гостевые ссылки Gofile временные; для постоянного хранения используйте свой аккаунт Gofile или PixelDrain.
- `local_manifest.xml` подбирает проекты Creek под Android 16 / `lineage-23.2`; для других веток AxionOS ревизии device/vendor/hardware в манифесте может потребоваться скорректировать.
- Не коммитьте `.env`, токены и ключи — используйте GitHub Secrets.
