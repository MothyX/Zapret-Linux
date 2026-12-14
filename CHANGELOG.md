# История изменений

## 1.0.0 — 2026-12-08

Релиз на основе Flowseal/zapret-discord-youtube и nfqws v72.13.

### Добавлено

- 22 стратегии Flowseal, nfqws + nftables/iptables NFQUEUE.
- Game filter, три режима ipset, обновление списков и hosts, systemd-сервис.
- Отдельные списки доменов по сервисам и генерируемые агрегаты.
- Ярлык на рабочем столе и безопасный запуск без пароля (root-owned код + обёртка).
- Каналы версий: stable/alpha/rc/test с публикацией prerelease.
- README на русском с оглавлением.

### Исправлено

- Обход каталога через имя стратегии и обработка symlink-ов.
- Фильтрация ipset `none`/`any` и обновление режима `loaded`.
- `ipset_set_mode` проверяет запись файлов и выставляет владельца.
- Пустой `ipset-all.txt` трактуется как `none`, а не `any`.
- `_download` отклоняет symlink-каталог, symlink-файл и каталог вместо файла.
- `update-lists` сохраняет режим `loaded` и обновляет активный ipset.
- Статус и диагностика сверяют PID с `nfqws`, а не только с pidfile.
- Атомарная запись `/etc/hosts`; `hosts update` требует явный sudo.
- systemd-сервис использует только root-owned код.
- Меню не завершается при ошибках сервисов, ярлыка и permissions — возвращает в меню.
- `install.sh --no-permissions` ставит systemd-сервис напрямую, не через устаревшую обёртку.
- Меню запуска проверяет имя сетевого интерфейса.
- GitHub Actions обновлены до `actions/checkout@v7.0.1`.
- Удалены лишние комментарии вне `strategies/`.

### Не проверялось

Реальная работа nfqws/nftables на Linux. Перед использованием выполните:

```bash
sudo ./zapret.sh test all
sudo ./zapret.sh diagnostics
```

### Установка

```bash
tar -xzf zapret-linux-1.0.0.tar.gz
cd zapret-linux-1.0.0
sudo ./install.sh
```

Проверка архива:

```bash
sha256sum -c SHA256SUMS.txt
```
