# SRT-proxy в Yandex Cloud

Скрипт поднимает VPS в Yandex Cloud и разворачивает SRT-proxy через готовый Docker-образ `garaninapps/srt_proxy_pro`. По смыслу это такой же подход, как в соседнем проекте `../vdo`: локальный `yc`-скрипт управляет VM, security group и inventory, а Ansible настраивает сервер.

## Что нужно заранее

1. Аккаунт Yandex Cloud с платежным аккаунтом и каталогом.
2. Установленный и настроенный `yc` CLI:

```bash
yc init
```

3. SSH-ключ на локальной машине:

```bash
ls ~/.ssh/id_ed25519.pub
```

4. Установленный Ansible:

```bash
ansible --version
```

## Первый запуск

Скопируйте конфиг:

```bash
cp yc.env.example yc.env
```

`yc.env`, `group_vars/srt_proxy.yml` и `inventory.generated.yml` не публикуются в git: там могут быть ID каталогов и локальные пути к SSH-ключам.

Проверьте основные значения в `yc.env`:

```bash
YC_INSTANCE_NAME=srt-proxy
YC_NETWORK_NAME=vdo-ninja-net
YC_CREATE_NETWORK=false
YC_SUBNET_NAME=vdo-ninja-ru-central1-a
YC_CREATE_SUBNET=false
YC_SSH_ALLOW_CIDR=0.0.0.0/0
YC_SRT_PROXY_DOCKER_IMAGE=garaninapps/srt_proxy_pro
YC_SRT_PROXY_API_PORT=8088
YC_SRT_PROXY_UDP_MIN_PORT=20000
YC_SRT_PROXY_UDP_MAX_PORT=20400
YC_SRT_PROXY_ALLOW_PORT_STICKY=true
```

Для безопасности лучше заменить `YC_SSH_ALLOW_CIDR` на ваш IP, например:

```bash
YC_SSH_ALLOW_CIDR=203.0.113.10/32
```

По умолчанию скрипт использует существующую сеть и подсеть из `../vdo`:

```text
vdo-ninja-net
vdo-ninja-ru-central1-a
```

Проверить их можно так:

```bash
yc vpc network list
yc vpc subnet list
```

Если нужно использовать другие существующие сеть и подсеть, укажите их имена в `yc.env`:

```bash
YC_NETWORK_NAME=<имя_существующей_сети>
YC_CREATE_NETWORK=false
YC_SUBNET_NAME=<имя_существующей_подсети>
YC_CREATE_SUBNET=false
```

## Поднять сервер

```bash
scripts/yc-vps.sh up
```

Команда создаст VM, откроет входящие порты в security group, дождется SSH и запустит Ansible.

После завершения посмотрите IP:

```bash
scripts/yc-vps.sh status
```

SRT-proxy будет доступен так:

```text
http://<public-ip>:8088
```

Для SRT используйте UDP-пул:

```text
<public-ip>:20000-20400
```

## Firewall

Скрипт открывает эти входящие порты и в Yandex Cloud security group, и в UFW на сервере:

```text
TCP: 8088
UDP: 20000-20400
```

SSH открыт по `YC_SSH_ALLOW_CIDR`.

## Sticked Port

Контейнер запускается с `ALLOW_PORT_STICKY=ON`, если `YC_SRT_PROXY_ALLOW_PORT_STICKY=true`.

Для фиксированного порта выберите любой четный порт между `20004` и `20390`, например:

```text
<public-ip>:20330
```

## Остановить или удалить

Остановить VM без удаления:

```bash
scripts/yc-vps.sh stop
```

Так вы не платите за CPU/RAM, но диск продолжает тарифицироваться.

Запустить остановленную VM:

```bash
scripts/yc-vps.sh start
```

Полностью удалить VM и диск после использования:

```bash
scripts/yc-vps.sh down
```

Это основной вариант для разовых событий, чтобы не платить за простой.

## Полная уборка

Если созданные сеть/подсеть/security group тоже нужно удалять при `down`, включите в `yc.env`:

```bash
YC_CLEANUP_INFRA_ON_DOWN=true
```

Не включайте это, если эти ресурсы используются другими проектами.

## Частые команды

```bash
scripts/yc-vps.sh up       # создать и настроить сервер
scripts/yc-vps.sh status   # показать статус и IP
scripts/yc-vps.sh stop     # остановить без удаления диска
scripts/yc-vps.sh start    # запустить остановленную VM
scripts/yc-vps.sh down     # удалить VM и диск
```
