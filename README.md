# Zapret-Linux

Linux-порт [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube).
Вместо драйвера WinDivert используется **nfqws** из
[bol-van/zapret](https://github.com/bol-van/zapret) и **nftables/iptables
NFQUEUE**. Стратегии, списки, fake-пейлоады и логика обхода сохранены; отличается
только слой запуска и фильтрации пакетов.

## Содержание

- [Возможности](#возможности)
- [Требования](#требования)
- [Быстрый старт](#быстрый-старт)
- [Команды](#команды)
- [Стратегии](#стратегии)
- [Game filter](#game-filter)
- [Режимы ipset](#режимы-ipset)
- [Списки и сервисы](#списки-и-сервисы)
- [hosts для GitHub/Telegram](#hosts-для-githubtelegram)
- [Ярлык и запуск без пароля](#ярлык-и-запуск-без-пароля)
- [systemd](#systemd)
- [Пользовательские стратегии](#пользовательские-стратегии)
- [Решение проблем](#решение-проблем)
- [Удаление](#удаление)
- [Лицензия и благодарности](#лицензия-и-благодарности)

## Возможности

- 22 стратегии Flowseal, сконвертированные в конфиги nfqws.
- nftables (основной) и iptables (резервный) backend.
- В очередь попадают только первые пакеты соединения — низкая нагрузка на CPU.
- Тестирование стратегий по Discord/YouTube/Google/Cloudflare и автоподбор.
- Game filter для TCP/UDP-портов `1024-65535`.
- Три режима ipset: `loaded`, `none`, `any`.
- Обновление списков и `hosts` из upstream Flowseal.
- Отдельные списки доменов по сервисам (`lists/services/`) с включением и
  выключением.
- Ярлык на рабочем столе и запуск без пароля через узкую sudo-обёртку.
- systemd-сервис.
- Пользовательские `.conf`-стратегии и ограниченная поддержка `.bat`.

## Требования

- Linux с `bash` 4+.
- `nftables` (рекомендуется) или `iptables` + `ip6tables`.
- `curl` для тестов и обновления списков.
- root/sudo для nfqws, NFQUEUE и изменения firewall.
- Ядро с `nfnetlink_queue` и `nf_conntrack` (обычно уже есть).

В комплекте идёт статический `nfqws` v72.13 для `x86_64`, `aarch64` и
`armv7l`. Дополнительные библиотеки не нужны.

**DoH/DoT настоятельно рекомендуется.** Шифрованный DNS часто делает обход
стабильнее. Настройте его в браузере или системе — проект не меняет DNS
автоматически.

## Быстрый старт

```bash
cd Zapret-Linux

# 1. Подготовка: conf.env, зависимости, симлинк, сервисные списки,
#    ярлык и запуск без пароля
sudo ./install.sh

# 2. Тест стратегий (может занять несколько минут)
sudo ./zapret.sh test all

# 3. Запуск выбранной стратегии
sudo ./zapret.sh start general

# 4. Опционально: автозапуск
sudo ./zapret.sh service install
```

После `install.sh` меню открывается без запроса sudo:

```bash
./zapret.sh menu
```

Минимальная установка без ярлыка и запуска без пароля:

```bash
sudo ./install.sh --no-desktop --no-permissions
```

Если `install.sh` не нужен:

```bash
sudo ./zapret.sh install-deps
sudo ./zapret.sh start general
```

## Команды

```text
zapret.sh menu                  Интерактивное меню
zapret.sh list                  Список стратегий
zapret.sh start [стратегия]     Запустить в фоне
zapret.sh run                   Запустить в foreground (systemd)
zapret.sh stop                  Остановить и убрать правила firewall
zapret.sh restart [стратегия]   Перезапустить
zapret.sh status                Показать состояние
zapret.sh test [стратегия|all]  Проверить доступность целей
zapret.sh tune                  Автоподбор и сохранение лучшей стратегии
zapret.sh set <стратегия>       Сохранить стратегию в conf.env
zapret.sh game-filter <режим>   off | tcp | udp | all
zapret.sh ipset <режим>         status | loaded | none | any | update
zapret.sh update-lists          Обновить списки Flowseal
zapret.sh hosts <действие>      show | update | remove
zapret.sh services [команда]    Списки доменов по сервисам
zapret.sh desktop <действие>    install | remove | status
zapret.sh permissions <действие>  install | status | test | remove
zapret.sh service <действие>    status | install | remove | start | stop | restart
zapret.sh diagnostics           Диагностика окружения
zapret.sh install-deps          Установить nftables/curl
zapret.sh config [show|edit]    Показать или изменить конфигурацию
```

Опции `start` и `set`:

```text
-i, --interface IFACE          any или конкретный интерфейс
-fb, --firewall-backend B      auto | nftables | iptables
-gt, --gamefiltertcp
-gu, --gamefilterudp
--game-filter off|tcp|udp|all
```

Примеры:

```bash
sudo ./zapret.sh start general-FAKE-TLS-AUTO -i wlan0
sudo ./zapret.sh test all --quick
sudo ./zapret.sh game-filter all
sudo ./zapret.sh ipset none
```

## Стратегии

Все 22 стратегии лежат в `strategies/*.conf`:

- `general`, `general-ALT`, `general-ALT2..ALT13`, `general-EXP`
- `general-FAKE-TLS-AUTO`, `...-ALT`, `...-ALT2`, `...-ALT3`
- `general-SIMPLE-FAKE`, `...-ALT`, `...-ALT2`

Стратегия — обычный bash-массив:

```bash
STRATEGY_TCP_PORTS="80,443${GAME_TCP_PORTS}"
STRATEGY_UDP_PORTS="443${GAME_UDP_PORTS}"
STRATEGY_ARGS=(
  '--filter-udp=443'
  "--hostlist=${LISTS}/list-general.txt"
  '--dpi-desync=fake,split'
)
```

Как выбрать стратегию:

1. Включите DoH/DoT.
2. Отключите VPN/прокси и другие средства обхода.
3. Запустите `sudo ./zapret.sh test all`.
4. Возьмите стратегию с максимальным счётом.
5. Сохраните и запустите: `sudo ./zapret.sh set <имя>`, затем
   `sudo ./zapret.sh start`.

`sudo ./zapret.sh tune` делает то же самое интерактивно. Тесты используют цели
из `utils/targets.txt`; свой файл передаётся через `--targets my-targets.txt`
(он должен находиться внутри каталога данных проекта).

## Game filter

По умолчанию nfqws обрабатывает TCP `80,443,2053,2083,2087,2096,8443` и UDP
`443,19294-19344,50000-50100`. Game filter добавляет порты `1024-65535`:

```bash
sudo ./zapret.sh game-filter off    # выключен
sudo ./zapret.sh game-filter tcp    # TCP 1024-65535
sudo ./zapret.sh game-filter udp    # UDP 1024-65535
sudo ./zapret.sh game-filter all    # оба диапазона
```

## Режимы ipset

| Режим | Поведение |
|-------|-----------|
| `loaded` | Полный список подсетей Flowseal (`lists/ipset-all.txt.full`). Рекомендуется. |
| `none` | Только домены из hostlist-файлов; позитивные ipset-фильтры отключаются, исключения (`*-exclude`) сохраняются. |
| `any` | Весь трафик на выбранных портах; позитивные hostlist/ipset-фильтры отключаются, исключения (`*-exclude`) сохраняются. Максимальный охват и нагрузка. |

```bash
sudo ./zapret.sh ipset status
sudo ./zapret.sh ipset loaded
sudo ./zapret.sh ipset none
sudo ./zapret.sh ipset any
```

Переключение режима перезаписывает активный `lists/ipset-all.txt`; полный список
хранится в `lists/ipset-all.txt.full`, поэтому изменения обратимы.

## Списки и сервисы

```text
lists/list-general.txt        основные домены upstream
lists/list-google.txt         домены Google/YouTube upstream
lists/list-exclude.txt        исключения upstream
lists/ipset-exclude.txt       исключения по IP
lists/ipset-all.txt           активный ipset
lists/ipset-all.txt.full      полный ipset
lists/services/*.txt          дополнительные домены по сервисам
lists/list-*-user.txt         сгенерированные агрегаты (не в git)
lists/list-exclude-user.txt   ваши исключения
```

Формат hostlist: один домен на строку, `#` — комментарий. Поддомены
учитываются автоматически; `^domain.tld` включает только точное совпадение.

В `lists/services/` лежат `general`, `discord`, `youtube`, `google`,
`cloudflare`, `telegram`, `github`, `steam` и `other`. Сервисные списки
дополняют upstream: `list-general.txt` и `list-google.txt` активны всегда.
Каждый файл можно включать и выключать независимо (выключенный получает
суффикс `.txt.disabled`); новый `lists/services/name.txt` включается
автоматически.

```bash
./zapret.sh services                 # список сервисов и статусов
./zapret.sh services disable discord
./zapret.sh services enable discord
./zapret.sh services add discord example.com
./zapret.sh services create myservice
./zapret.sh services sync
```

Полноэкранный редактор доступен в меню (пункт **12**). Агрегаты пересобираются
при старте; после изменения списков перезапустите Zapret.

`update-lists` обновляет только upstream-файлы. Ваши `lists/services/*.txt` не
перезаписываются:

```bash
./zapret.sh update-lists
```

## hosts для GitHub/Telegram

Upstream поставляет список IP для GitHub и Telegram. Его можно добавить в
`/etc/hosts`:

```bash
./zapret.sh update-lists           # скачать utils/hosts.txt
sudo ./zapret.sh hosts show
sudo ./zapret.sh hosts update      # применить
sudo ./zapret.sh hosts remove      # откатить
```

Перед изменением создаётся резервная копия. Используйте осторожно: записи могут
конфликтовать с локальной сетью или DNS.

## Ярлык и запуск без пароля

`install.sh` по умолчанию создаёт ярлык и настраивает запуск без пароля:

```bash
./zapret.sh desktop install|status|remove
sudo ./zapret.sh permissions install
./zapret.sh permissions status|test
sudo ./zapret.sh permissions remove
```

Режим без пароля создаёт root-owned копию кода в
`/usr/local/lib/zapret-linux`, обёртку `/usr/local/sbin/zapret-linux` и выдаёт
NOPASSWD только этой обёртке (sudo или doas). Пользовательские данные
(`conf.env`, `lists/`, `utils/`) остаются в проекте и читаются безопасным
парсером без `source`.

Меню и ярлык работают от обычного пользователя; привилегированные действия
идут через обёртку. После изменения кода (не списков и не `conf.env`) обновите
копию:

```bash
sudo ./zapret.sh permissions install
```

Команда намеренно требует пароль. Чтобы вообще не настраивать запуск без
пароля, устанавливайте с `--no-permissions`.

## systemd

```bash
sudo ./zapret.sh service install   # создать и включить unit
sudo ./zapret.sh service status
sudo ./zapret.sh service restart
sudo ./zapret.sh service stop
sudo ./zapret.sh service remove
```

Unit: `/etc/systemd/system/zapret-linux.service`. Он запускает
`zapret.sh run` в foreground и очищает firewall при остановке.
`service install` использует root-owned копию кода; если вы пропустили
настройку без пароля, сначала выполните `sudo ./zapret.sh permissions install`.

Логи:

```bash
journalctl -u zapret-linux -f
```

## Пользовательские стратегии

Скопируйте любой файл из `strategies/` и измените аргументы:

```bash
STRATEGY_TCP_PORTS="80,443,2053"
STRATEGY_UDP_PORTS="443"
STRATEGY_ARGS=(
  '--filter-tcp=443'
  "--hostlist=${LISTS}/list-general.txt"
  '--dpi-desync=fake,split'
  '--dpi-desync-fake-tls=!'
)
```

Не добавляйте `--wf-tcp`/`--wf-udp` — это опции WinDivert, nfqws их не
понимает. Порты задаются через `STRATEGY_TCP_PORTS`/`STRATEGY_UDP_PORTS` или
`--filter-tcp`/`--filter-udp`.

Windows `.bat`-стратегии тоже можно положить в `strategies/`. Парсер заменяет
`%BIN%`, `%LISTS%`, `%GameFilterTCP%`, `%GameFilterUDP%`, убирает `--wf-*` и
преобразует `^!` в `!`. Поддерживается только простая токенизация; сложные
`.bat` лучше переписать в `.conf`.

## Решение проблем

Начните здесь:

```bash
sudo ./zapret.sh diagnostics
journalctl -u zapret-linux -f
```

- **nfqws не запускается:** проверьте root, `chmod +x bin/nfqws*`,
  nftables/iptables, `nfnetlink_queue` и что NFQUEUE 200 не занята.
- **Правила nftables отсутствуют:** посмотрите
  `sudo nft list table inet zapret_unix`; если nft недоступен, используйте
  `--firewall-backend iptables`.
- **Пропал интернет после запуска:** выполните `sudo ./zapret.sh stop`,
  проверьте лог, попробуйте другую стратегию или `--game-filter off`.
- **YouTube работает, Discord нет (или наоборот):** попробуйте
  `general-FAKE-TLS-AUTO` или `general-ALT*`, с `--quic` и без.
- **`nf_conntrack_checksum=1`:** некоторые драйверы и виртуализация ломают
  desync:

  ```bash
  sudo sysctl -w net.netfilter.nf_conntrack_checksum=0
  ```

  Чтобы сохранить, добавьте `net.netfilter.nf_conntrack_checksum=0` в
  `/etc/sysctl.d/99-zapret.conf` и выполните `sudo sysctl --system`.
- **Конфликт с VPN/Docker:** укажите интерфейс через `-i`, временно отключите
  VPN или попробуйте backend iptables.

## Удаление

```bash
sudo ./uninstall.sh
```

Удаляет сервис, симлинк, блок hosts, ярлыки, настройку запуска без пароля и
правила firewall. Каталог проекта сохраняется. Полное удаление:

```bash
sudo ./uninstall.sh --purge
```
## Лицензия и благодарности

MIT. См. `LICENSE.txt`.

Проект основан на:

- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) — стратегии, списки, fake-пейлоады, оригинальная идея.
- [bol-van/zapret](https://github.com/bol-van/zapret) — nfqws и документация.
- [Sergeydigl3/zapret-discord-youtube-linux](https://github.com/Sergeydigl3/zapret-discord-youtube-linux) — правила nftables/iptables, идеи CLI и auto-tune.

Подробности — в `NOTICE`.
