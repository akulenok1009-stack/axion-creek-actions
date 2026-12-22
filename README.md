# AxionOS для Xiaomi Creek — сборка в GitHub Actions

Репозиторий для автоматической сборки **AxionOS** (`lineage-23.2`, Android 16) для **Xiaomi Creek** (Redmi 15 4G / POCO M7 4G) на GitHub Actions.

Workflow поддерживает две сборки:

- `vanilla` — без Google-сервисов (`axion creek <build_type> va`)
- `gapps` — с Google-сервисами (`axion creek <build_type> gms`)

## Что делает пайплайн

1. Очищает диск раннера, проверяет свободное место и при необходимости создаёт swap.
2. Устанавливает зависимости сборки AOSP и `repo`.
3. Делает `repo init`/`repo sync` AxionOS (`https://github.com/AxionAOSP/android.git`, ветка `lineage-23.2`) и применяет `local_manifest.xml` с проектами Creek.
4. Устанавливает ключи подписи в `vendor/lineage-priv/keys` и добавляет mainline sepolicy-сертификаты в `keys.mk`.
5. Патчит `TARGET_DISABLE_EPPE := true` в `device/xiaomi/creek/lineage_creek.mk`.
6. Собирает ROM через `axion creek <build_type> <va|gms>` и `ax -br`.
7. Находит готовый ZIP и `recovery.img`, загружает их на PixelDrain, отправляет уведомления в Telegram и (опционально) создаёт GitHub Release.

## ⚠️ Важно: требования к раннеру

Полная сборка AOSP 16 требует примерно **200–300 ГБ свободного места**, **32+ ГБ RAM** и **8+ ядер**. Стандартный бесплатный `ubuntu-latest` (4 vCPU, 16 ГБ RAM, ~125 ГБ свободно даже после очистки) для этого **не подходит** — workflow заранее остановится с понятной ошибкой, не потратив часы на sync.

Для проверки используется `min_free_gb` (по умолчанию `200`). Если места меньше, job падает на первом шаге с объяснением.

### Вариант 1 — GitHub-hosted larger runner (платно)

Larger runner — это не отдельная технология, а обычный GitHub-hosted раннер с увеличенными ресурсами: GitHub поднимает VM с большим CPU/RAM/диском, а вы платите за минуты работы.

Доступны только организациям на планах **GitHub Team** или **Enterprise Cloud** (личный аккаунт Free/Pro их создать не может), требуют привязанную карту и оплачиваются поминутно даже в публичном репозитории: например, 8-core/32 GB/300 GB — около **$0.022/мин (~$1.32/час)**, 16-core/64 GB/600 GB — около **$0.042/мин (~$2.52/час)**.

Нужен минимум **8-core / 32 GB / 300 GB SSD**, лучше **16-core / 64 GB / 600 GB**. Создайте runner в настройках организации (`Settings → Actions → Runners`) и укажите в поле `runner` его метку (например, `ubuntu-8core`).

### Вариант 2 — self-hosted runner (бесплатно по Actions, но нужно своё железо)

Подойдёт ваш ПК/сервер/mini-PC на Ubuntu 22.04/24.04/26.04 с **300+ ГБ свободного SSD**, **32+ ГБ RAM**, **8+ ядрами** и `sudo` без пароля (нужен для установки пакетов и swap). GitHub Actions в этом случае бесплатно оркестрирует сборку, а вычисления идут на вашей машине.

1. `Settings → Actions → Runners → New self-hosted runner`
2. Выполните команды установки и регистрации на машине.
3. Запустите раннер: `./run.sh` (или установите как сервис).
4. При запуске workflow укажите `runner = self-hosted`.

Скрипты сами установят зависимости и `repo`, если их нет. Исходники каждый раз скачиваются заново в соседнюю папку `axion-src-<variant>` рядом с workspace.

## Настройка секретов

Откройте `Settings → Secrets and variables → Actions` и добавьте secrets:

| Secret | Обязателен | Назначение |
|---|---|---|
| `TG_TOKEN` | нет | Токен Telegram-бота от `@BotFather` (можно с префиксом `bot`) |
| `TG_CHAT` | нет | ID чата/канала/группы для уведомлений |
| `PIXELDRAIN` | нет | API-ключ PixelDrain для загрузки ROM и `recovery.img` |
| `SIGNING_KEYS_B64` | нет | Свои ключи подписи: `base64` от `tar.gz` содержимого `vendor/lineage-priv/keys` |

Если `TG_TOKEN`/`TG_CHAT` не заданы — Telegram-уведомления просто пропускаются. Если не задан `PIXELDRAIN` — сборка продолжится, но ссылок на скачивание не будет (можно включить `create_release`). Если не задан `SIGNING_KEYS_B64` — используются публичные ключи из `saroj-nokia/keys-for-lineage20` (ветка `main`).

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
| `variant` | `both` | `both` (vanilla + gapps), `vanilla` или `gapps` |
| `build_type` | `userdebug` | `userdebug`, `user` или `eng` |
| `runner` | `ubuntu-latest` | Метка раннера: `ubuntu-latest`, метка larger runner или `self-hosted` |
| `min_free_gb` | `200` | Минимум свободного места (GiB); `0` отключить проверку |
| `swap_gb` | `16` | Размер swap-файла (GiB), создаётся при RAM < 28 ГБ; `0` отключить |
| `create_release` | `false` | Создать GitHub Release с ZIP и `recovery.img` (лимит 2 ГиБ на файл) |

Пример запуска через CLI:

```bash
gh workflow run "Build AxionOS for Creek" \
  -f variant=gapps \
  -f build_type=userdebug \
  -f runner=self-hosted

gh run watch
```

При `variant=both` запускаются два параллельных job'а матрицы — `vanilla` и `gapps`.

## Структура репозитория

```text
.github/workflows/build.yml   # GitHub Actions workflow (workflow_dispatch)
local_manifest.xml            # Creek-проекты поверх манифеста AxionOS
scripts/prepare_runner.sh     # очистка диска, проверка места, swap
scripts/install_deps.sh       # пакеты сборки + repo
scripts/build.sh              # sync, ключи, патчи, сборка, upload, Telegram
```

## Источники

- AxionOS: <https://github.com/AxionAOSP/android> (ветка `lineage-23.2`)
- Device tree: <https://github.com/XiaomiCreek/android_device_xiaomi_creek> (ветка `cnb`)
- Остальные Creek-репозитории: <https://github.com/XiaomiCreek> (device/vendor/camera/sepolicy/hardware/kernel)
- Оригинальные скрипты-референс: <https://github.com/nuruszama/build_scripts>

`local_manifest.xml` содержит только проекты, специфичные для Creek; базовая часть Android/Axion приходит из манифеста AxionOS.

## Ограничения

- Таймаут job'а — 6 часов (`timeout-minutes: 360`), это лимит GitHub-hosted раннеров. На 8+ ядрах сборка обычно укладывается; на слабом self-hosted может потребоваться больше времени.
- GitHub-hosted раннеры эфемерны: каждый запуск — чистая сборка с нуля. GitHub Release ограничен 2 ГиБ на ассет; большие ROM лучше публиковать через PixelDrain. Для `create_release` на self-hosted раннере должен быть установлен `gh` CLI (на GitHub-hosted он уже есть).
- Не коммитьте `.env`, токены и ключи — используйте GitHub Secrets.
