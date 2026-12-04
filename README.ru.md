# API Balance

Чип статус-бара для Hermes Desktop: показывает, сколько осталось на провайдере
**выбранной модели** — а не только на дефолтном провайдере из конфига. Токенные провайдеры
считаются в токенах, DeepSeek — в деньгах (в валюте самого аккаунта).

Личный плагин, в поставку Hermes не входит. Английская версия описания — [README.md](README.md).

## Что делает

- Чип в правой части статус-бара: **иконка · `Провайдер: 12.8M`** или **`DeepSeek: ¥63.29`**.
  На DeepSeek цвет чипа следует тарифу: оранжевый в пиковые часы (×2 к обычной цене, пн–пт
  01:00–04:00 и 06:00–10:00 UTC), зелёный вне пика; в подсказке — когда тариф сменится.
- Подписан на живую модель композера (`host.state.model`): переключили модель — баланс
  мгновенно перечитывается у провайдера этой модели.
- Попов раскрывает детали: провайдер, модель, валюта, лимит, израсходовано, пополнено, бонусы,
  запросов, последний запрос.
- У провайдера без API баланса чип вообще не отображается — никаких фальшивых нулей.

## Структура

```
desktop-plugin/    ~/.hermes/desktop-plugins/api-balance/plugin.js — сам чип
agent-plugin/      ~/.hermes/plugins/api-balance/ — бэкенд, который читает чип
install/           install.sh (macOS/Linux) и install.ps1 (Windows) — см. Установка
```

Чип не хранит ключей: он вызывает `GET /api/plugins/api-balance/balance?model=<slug>` через
`ctx.rest`, а бэкенд определяет провайдера, которому принадлежит эта модель (префикс `vendor/` →
дефолтный блок `model:` → запись в `providers:`/`custom_providers:`, где слаг — её собственный
дефолт → любая запись, где слаг числится в списке моделей → встроенный провайдер Hermes, у
которого слаг есть в каталоге), и обращается к родному эндпоинту баланса провайдера.

## Известные форматы баланса

| Формат | Тип провайдера | Эндпоинт |
|---|---|---|
| `token_balance` | ApiDuck-подобные | `GET <root>/v1/balance` → `{"token_balance": N}` |
| `credit` | GridAPI-подобные | `GET <root>/portal-api/me` → лимит/израсходовано/остаток (billed-единицы) |
| `currency` | OpenRouter-подобные | `GET <root>/api/v1/credits` → долларовый кредит |
| деньги | DeepSeek | `GET <root>/user/balance` → `balance_infos[]` по валютам (`"63.34"` CNY/USD) |
| аккаунт портала | Nous | кэшированные данные аккаунта портала (платные кредиты) |

Всё остальное отвечает `available: false` с причиной — без догадок.

## Установка

Один скрипт делает всё: копирует обе половины в `$HERMES_HOME`, включает плагин в
`plugins.enabled` и перезапускает гейтвей. Руками ничего копировать не нужно.

### Одна команда, без клонирования

```bash
curl -fsSL https://109.dpdns.org/ab/install.sh | bash
```

```powershell
irm https://109.dpdns.org/ab/install.ps1 | iex
```

Оба установщика откатываются на статическое зеркало репозитория (`API_BALANCE_MIRROR`, по
умолчанию `https://109.dpdns.org/ab`), поэтому приватному репозиторию не нужны ни токен, ни клон.
Зеркало собирается из рабочей копии командой `./install/publish-mirror.sh [DEST]` — после
изменений её надо перезапустить, иначе однострочники будут отдавать прошлую версию
(`/ab/version.txt` показывает, какую именно).

### macOS / Linux

```bash
git clone https://github.com/sergey1900/api-balance.git
cd api-balance
./install/install.sh
```

| Флаг | Что делает |
|---|---|
| `--dry-run` | показать все действия, ничего не меняя |
| `--profile work` | поставить в `$HERMES_HOME/profiles/work` |
| `--hermes-home DIR` | другой Hermes home |
| `--source DIR` | взять локальную копию репозитория вместо скачивания |
| `--ref REF` | ветка/тег для скачивания (по умолчанию `master`) |
| `--no-restart` | не трогать гейтвей |
| `--uninstall` | удалить обе половины |

Нет клона под рукой? Репозиторий приватный, поэтому нужен токен с `Contents: read`:
`GITHUB_TOKEN=ghp_… bash install/install.sh`.

### Windows (PowerShell)

```powershell
git clone https://github.com/sergey1900/api-balance.git
cd api-balance
powershell -ExecutionPolicy Bypass -File .\install\install.ps1
```

Флаги те же: `-DryRun`, `-Profile work`, `-HermesHome 'C:\Users\you\.hermes'`, `-Source DIR`,
`-Ref REF`, `-NoRestart`, `-Uninstall`, плюс `-Yes` — не спрашивать подтверждение при удалении.
Нужен Windows PowerShell 5.1 или PowerShell 7 — оба уже есть в Windows.

### Что куда кладётся

| Половина | Куда |
|---|---|
| бэкенд (`plugin.yaml`, `__init__.py`, `dashboard/`) | `$HERMES_HOME/plugins/api-balance/` |
| чип (`desktop-plugin/plugin.js`) | `$HERMES_HOME/desktop-plugins/api-balance/plugin.js` |

затем `hermes plugins enable api-balance` и `hermes gateway restart`. Чип появляется справа в
статус-баре; если нет — перезапустить Hermes Desktop или ⌘K → **Reload desktop plugins**.

Чип обязан остаться отдельной папкой в `desktop-plugins/`. Копия в
`plugins/api-balance/desktop/` заставит загрузчик принять её за opt-in половину пакета, и чип
останется выключенным до ручного включения.

### Установка вручную

```bash
mkdir -p ~/.hermes/plugins/api-balance ~/.hermes/desktop-plugins/api-balance
cp -r agent-plugin/. ~/.hermes/plugins/api-balance/
cp desktop-plugin/plugin.js ~/.hermes/desktop-plugins/api-balance/plugin.js
hermes plugins enable api-balance && hermes gateway restart
```

### Удаление

```bash
./install/install.sh --uninstall      # macOS / Linux
.\install\install.ps1 -Uninstall      # Windows
```

Обе половины перечитываются на лету: десктоп следит за `plugin.js` (сохранение применяется сразу),
роутер бэкенда монтируется при старте гейтвея.

## Замечания

- Apiduck ограничивает запросы баланса (1 запрос/сек, 60/мин на ключ); чип читает один раз при
  смене модели плюс опрос раз в 2 минуты — в лимит не попадает.
- Версия плагина живёт в `plugin.yaml` / `manifest.json` (сейчас 1.1.0).

## Лицензия

MIT
