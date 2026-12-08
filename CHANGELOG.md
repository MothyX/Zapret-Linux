# История изменений

## 1.0.0-beta — 2026-12-08

Бета-релиз на основе Flowseal/zapret-discord-youtube и nfqws v72.13.

### Добавлено

- 22 стратегии Flowseal, nfqws + nftables/iptables NFQUEUE.
- Game filter, три режима ipset, обновление списков и hosts, systemd-сервис.
- Отдельные списки доменов по сервисам и генерируемые агрегаты.
- Ярлык на рабочем столе и безопасный запуск без пароля (root-owned код + обёртка).
- Каналы версий: stable/alpha/beta/rc/test с публикацией prerelease.
- README на русском с оглавлением.

### Исправлено

- Обход каталога через имя стратегии и обработка symlink-ов.
- Фильтрация ipset `none`/`any` и обновление режима `loaded`.
- Атомарная запись `/etc/hosts`; `hosts update` требует явный sudo.
- systemd-сервис использует только root-owned код.
- Удалены лишние комментарии вне `strategies/`.

```bash
sudo ./zapret.sh test all
sudo ./zapret.sh diagnostics
```

### Установка

```bash
tar -xzf zapret-linux-1.0.0-beta.tar.gz
cd zapret-linux-1.0.0-beta
sudo ./install.sh
```

Проверка архива:

```bash
sha256sum -c SHA256SUMS.txt
```
