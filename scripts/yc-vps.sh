#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="${SRT_PROXY_YC_CONFIG:-$ROOT_DIR/yc.env}"

if [[ -f "$CONFIG_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
fi

ACTION="${1:-help}"

YC_INSTANCE_NAME="${YC_INSTANCE_NAME:-srt-proxy}"
YC_ZONE="${YC_ZONE:-ru-central1-a}"
YC_NETWORK_NAME="${YC_NETWORK_NAME:-vdo-ninja-net}"
YC_CREATE_NETWORK="${YC_CREATE_NETWORK:-false}"
YC_SUBNET_NAME="${YC_SUBNET_NAME:-vdo-ninja-ru-central1-a}"
YC_CREATE_SUBNET="${YC_CREATE_SUBNET:-false}"
YC_SUBNET_RANGE="${YC_SUBNET_RANGE:-10.10.0.0/24}"
YC_SECURITY_GROUP_ID="${YC_SECURITY_GROUP_ID:-}"
YC_SECURITY_GROUP_NAME="${YC_SECURITY_GROUP_NAME:-srt-proxy-sg}"
YC_SSH_ALLOW_CIDR="${YC_SSH_ALLOW_CIDR:-0.0.0.0/0}"
YC_USE_STATIC_IP="${YC_USE_STATIC_IP:-false}"
YC_STATIC_IP_NAME="${YC_STATIC_IP_NAME:-srt-proxy-ip}"
YC_DELETE_STATIC_IP_ON_DOWN="${YC_DELETE_STATIC_IP_ON_DOWN:-true}"
YC_CLEANUP_INFRA_ON_DOWN="${YC_CLEANUP_INFRA_ON_DOWN:-false}"
YC_SRT_PROXY_DOCKER_IMAGE="${YC_SRT_PROXY_DOCKER_IMAGE:-garaninapps/srt_proxy_pro}"
YC_SRT_PROXY_API_PORT="${YC_SRT_PROXY_API_PORT:-8088}"
YC_SRT_PROXY_UDP_MIN_PORT="${YC_SRT_PROXY_UDP_MIN_PORT:-20000}"
YC_SRT_PROXY_UDP_MAX_PORT="${YC_SRT_PROXY_UDP_MAX_PORT:-20400}"
YC_SRT_PROXY_ALLOW_PORT_STICKY="${YC_SRT_PROXY_ALLOW_PORT_STICKY:-true}"
YC_PLATFORM="${YC_PLATFORM:-standard-v3}"
YC_CORES="${YC_CORES:-2}"
YC_MEMORY="${YC_MEMORY:-2G}"
YC_CORE_FRACTION="${YC_CORE_FRACTION:-100}"
YC_DISK_SIZE="${YC_DISK_SIZE:-20G}"
YC_DISK_TYPE="${YC_DISK_TYPE:-network-ssd}"
YC_IMAGE_FAMILY="${YC_IMAGE_FAMILY:-ubuntu-2404-lts}"
YC_SSH_PUBLIC_KEY="${YC_SSH_PUBLIC_KEY:-$HOME/.ssh/id_ed25519.pub}"
YC_SSH_PRIVATE_KEY="${YC_SSH_PRIVATE_KEY:-$HOME/.ssh/id_ed25519}"
YC_SSH_USER="${YC_SSH_USER:-yc-user}"
YC_GENERATED_INVENTORY="${YC_GENERATED_INVENTORY:-inventory.generated.yml}"

YC_SCOPE_ARGS=()
if [[ -n "${YC_PROFILE:-}" ]]; then
  YC_SCOPE_ARGS+=(--profile "$YC_PROFILE")
fi
if [[ -n "${YC_FOLDER_ID:-}" ]]; then
  YC_SCOPE_ARGS+=(--folder-id "$YC_FOLDER_ID")
fi
if [[ -n "${YC_CLOUD_ID:-}" ]]; then
  YC_SCOPE_ARGS+=(--cloud-id "$YC_CLOUD_ID")
fi

usage() {
  cat <<'USAGE'
Использование:
  scripts/yc-vps.sh create   Создать VM, security group и inventory
  scripts/yc-vps.sh up       Создать инфраструктуру, VM, дождаться SSH и запустить Ansible
  scripts/yc-vps.sh start    Запустить остановленную VM
  scripts/yc-vps.sh stop     Остановить VM без удаления диска
  scripts/yc-vps.sh status   Показать статус VM и публичный IP
  scripts/yc-vps.sh ip       Показать публичный IP
  scripts/yc-vps.sh deploy   Запустить Ansible на уже созданной VM
  scripts/yc-vps.sh down     Удалить VM после использования
  scripts/yc-vps.sh delete   Удалить VM, если она больше не нужна

Перед запуском:
  cp yc.env.example yc.env
  отредактируйте yc.env
  yc init

Примеры:
  scripts/yc-vps.sh create
  scripts/yc-vps.sh up
  scripts/yc-vps.sh stop
  scripts/yc-vps.sh down
USAGE
}

log() {
  printf '==> %s\n' "$*" >&2
}

die() {
  printf 'Ошибка: %s\n' "$*" >&2
  exit 1
}

yc_do() {
  yc "$@" "${YC_SCOPE_ARGS[@]}"
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "не найдена команда '$1'"
}

expand_path() {
  local value="$1"
  if [[ "$value" == "~/"* ]]; then
    printf '%s/%s' "$HOME" "${value#~/}"
  else
    printf '%s' "$value"
  fi
}

check_base_config() {
  require_command yc
  [[ -f "$(expand_path "$YC_SSH_PUBLIC_KEY")" ]] || die "не найден публичный SSH-ключ: $YC_SSH_PUBLIC_KEY"
}

instance_exists() {
  set +e
  yc_do compute instance get --name "$YC_INSTANCE_NAME" >/dev/null 2>&1
  local status=$?
  set -e
  return "$status"
}

instance_status() {
  yc_do compute instance get --name "$YC_INSTANCE_NAME" --format json --jq '.status'
}

instance_ip() {
  yc_do compute instance get --name "$YC_INSTANCE_NAME" --format json --jq '.network_interfaces[0].primary_v4_address.one_to_one_nat.address'
}

network_exists() {
  set +e
  yc_do vpc network get --name "$YC_NETWORK_NAME" >/dev/null 2>&1
  local status=$?
  set -e
  return "$status"
}

subnet_exists() {
  set +e
  yc_do vpc subnet get --name "$YC_SUBNET_NAME" >/dev/null 2>&1
  local status=$?
  set -e
  return "$status"
}

ensure_network() {
  log "Проверяю сеть $YC_NETWORK_NAME"
  if network_exists; then
    log "Сеть $YC_NETWORK_NAME уже существует"
    return
  fi

  if [[ "$YC_CREATE_NETWORK" != "true" ]]; then
    die "сеть $YC_NETWORK_NAME не найдена. Укажите существующую YC_NETWORK_NAME или включите YC_CREATE_NETWORK=true."
  fi

  log "Создаю сеть $YC_NETWORK_NAME"
  yc_do vpc network create --name "$YC_NETWORK_NAME" >/dev/null
}

ensure_subnet() {
  log "Проверяю подсеть $YC_SUBNET_NAME"
  if subnet_exists; then
    log "Подсеть $YC_SUBNET_NAME уже существует"
    return
  fi

  if [[ "$YC_CREATE_SUBNET" != "true" ]]; then
    die "подсеть $YC_SUBNET_NAME не найдена. Укажите существующую YC_SUBNET_NAME или включите YC_CREATE_SUBNET=true."
  fi

  log "Создаю подсеть $YC_SUBNET_NAME в зоне $YC_ZONE"
  yc_do vpc subnet create \
    --name "$YC_SUBNET_NAME" \
    --zone "$YC_ZONE" \
    --network-name "$YC_NETWORK_NAME" \
    --range "$YC_SUBNET_RANGE" \
    >/dev/null
}

address_exists() {
  set +e
  yc_do vpc address get --name "$YC_STATIC_IP_NAME" >/dev/null 2>&1
  local status=$?
  set -e
  return "$status"
}

static_ip_address() {
  yc_do vpc address get --name "$YC_STATIC_IP_NAME" --format json --jq '.external_ipv4_address.address'
}

ensure_static_ip() {
  [[ "$YC_USE_STATIC_IP" == "true" ]] || return

  if address_exists; then
    log "Статический IP $YC_STATIC_IP_NAME уже существует"
    static_ip_address
    return
  fi

  log "Создаю статический IP $YC_STATIC_IP_NAME"
  yc_do vpc address create \
    --name "$YC_STATIC_IP_NAME" \
    --external-ipv4 "zone=$YC_ZONE" \
    >/dev/null

  static_ip_address
}

security_group_id_by_name() {
  set +e
  local id
  id="$(yc_do vpc security-group get --name "$YC_SECURITY_GROUP_NAME" --format json --jq '.id' 2>/dev/null)"
  local status=$?
  set -e
  [[ "$status" -eq 0 ]] || return 0
  printf '%s' "$id"
}

ensure_security_group() {
  if [[ -n "$YC_SECURITY_GROUP_ID" ]]; then
    printf '%s' "$YC_SECURITY_GROUP_ID"
    return
  fi

  log "Проверяю security group $YC_SECURITY_GROUP_NAME"
  local existing_id
  existing_id="$(security_group_id_by_name)"
  if [[ -n "$existing_id" ]]; then
    printf '%s' "$existing_id"
    return
  fi

  log "Создаю security group $YC_SECURITY_GROUP_NAME"
  yc_do vpc security-group create \
    --name "$YC_SECURITY_GROUP_NAME" \
    --description "SRT-proxy security group" \
    --network-name "$YC_NETWORK_NAME" \
    --rule "direction=egress,port=any,protocol=tcp,v4-cidrs=[0.0.0.0/0]" \
    --rule "direction=egress,port=any,protocol=udp,v4-cidrs=[0.0.0.0/0]" \
    --rule "direction=ingress,port=22,protocol=tcp,v4-cidrs=[$YC_SSH_ALLOW_CIDR]" \
    --rule "direction=ingress,port=$YC_SRT_PROXY_API_PORT,protocol=tcp,v4-cidrs=[0.0.0.0/0]" \
    --rule "direction=ingress,from-port=$YC_SRT_PROXY_UDP_MIN_PORT,to-port=$YC_SRT_PROXY_UDP_MAX_PORT,protocol=udp,v4-cidrs=[0.0.0.0/0]" \
    >/dev/null

  security_group_id_by_name
}

write_inventory() {
  local ip="$1"
  local inventory_path
  if [[ "$YC_GENERATED_INVENTORY" = /* ]]; then
    inventory_path="$YC_GENERATED_INVENTORY"
  else
    inventory_path="$ROOT_DIR/$YC_GENERATED_INVENTORY"
  fi
  local private_key
  private_key="$(expand_path "$YC_SSH_PRIVATE_KEY")"

  cat > "$inventory_path" <<EOF
---
all:
  children:
    srt_proxy:
      hosts:
        $YC_INSTANCE_NAME:
          ansible_host: $ip
          ansible_user: $YC_SSH_USER
          ansible_ssh_private_key_file: $private_key
EOF

  log "Inventory обновлен: $inventory_path"
}

ensure_ansible_vars() {
  local vars_path="$ROOT_DIR/group_vars/srt_proxy.yml"
  if [[ -f "$vars_path" ]]; then
    log "Переменные Ansible уже есть: $vars_path"
    return
  fi

  [[ -n "$YC_SRT_PROXY_DOCKER_IMAGE" ]] || die "заполните YC_SRT_PROXY_DOCKER_IMAGE в yc.env"
  [[ "$YC_SRT_PROXY_API_PORT" =~ ^[0-9]+$ ]] || die "YC_SRT_PROXY_API_PORT должен быть числом"
  [[ "$YC_SRT_PROXY_UDP_MIN_PORT" =~ ^[0-9]+$ ]] || die "YC_SRT_PROXY_UDP_MIN_PORT должен быть числом"
  [[ "$YC_SRT_PROXY_UDP_MAX_PORT" =~ ^[0-9]+$ ]] || die "YC_SRT_PROXY_UDP_MAX_PORT должен быть числом"
  (( YC_SRT_PROXY_UDP_MAX_PORT >= YC_SRT_PROXY_UDP_MIN_PORT )) || die "YC_SRT_PROXY_UDP_MAX_PORT должен быть не меньше YC_SRT_PROXY_UDP_MIN_PORT"

  log "Создаю переменные Ansible: $vars_path"
  cat > "$vars_path" <<EOF
---
srt_proxy_docker_image: $YC_SRT_PROXY_DOCKER_IMAGE
srt_proxy_container_name: srt-proxy
srt_proxy_api_port: $YC_SRT_PROXY_API_PORT
srt_proxy_udp_min_port: $YC_SRT_PROXY_UDP_MIN_PORT
srt_proxy_udp_max_port: $YC_SRT_PROXY_UDP_MAX_PORT
srt_proxy_allow_port_sticky: $YC_SRT_PROXY_ALLOW_PORT_STICKY

ssh_allow_cidr: $YC_SSH_ALLOW_CIDR
enable_unattended_upgrades: true
EOF
}

create_vm() {
  check_base_config
  ensure_network
  ensure_subnet

  if instance_exists; then
    log "VM $YC_INSTANCE_NAME уже существует"
    write_inventory "$(instance_ip)"
    return
  fi

  local security_group_id
  security_group_id="$(ensure_security_group)"
  [[ -n "$security_group_id" ]] || die "не удалось получить ID security group"

  local network_interface
  if [[ "$YC_USE_STATIC_IP" == "true" ]]; then
    local static_ip
    static_ip="$(ensure_static_ip)"
    [[ -n "$static_ip" ]] || die "не удалось получить статический IP"
    network_interface="subnet-name=$YC_SUBNET_NAME,nat-address=$static_ip,security-group-ids=$security_group_id"
  else
    network_interface="subnet-name=$YC_SUBNET_NAME,nat-ip-version=ipv4,security-group-ids=$security_group_id"
  fi

  log "Создаю VM $YC_INSTANCE_NAME"
  yc_do compute instance create \
    --name "$YC_INSTANCE_NAME" \
    --zone "$YC_ZONE" \
    --platform "$YC_PLATFORM" \
    --cores "$YC_CORES" \
    --memory "$YC_MEMORY" \
    --core-fraction "$YC_CORE_FRACTION" \
    --network-interface "$network_interface" \
    --create-boot-disk "image-folder-id=standard-images,image-family=$YC_IMAGE_FAMILY,type=$YC_DISK_TYPE,size=$YC_DISK_SIZE,auto-delete=true" \
    --ssh-key "$(expand_path "$YC_SSH_PUBLIC_KEY")"

  write_inventory "$(instance_ip)"
}

start_vm() {
  check_base_config
  instance_exists || die "VM $YC_INSTANCE_NAME не найдена. Сначала выполните create."

  local status
  status="$(instance_status)"
  if [[ "$status" == "RUNNING" ]]; then
    log "VM уже запущена"
  else
    log "Запускаю VM $YC_INSTANCE_NAME"
    yc_do compute instance start --name "$YC_INSTANCE_NAME"
  fi

  write_inventory "$(instance_ip)"
}

stop_vm() {
  require_command yc
  instance_exists || die "VM $YC_INSTANCE_NAME не найдена"

  local status
  status="$(instance_status)"
  if [[ "$status" == "STOPPED" ]]; then
    log "VM уже остановлена"
    return
  fi

  log "Останавливаю VM $YC_INSTANCE_NAME"
  yc_do compute instance stop --name "$YC_INSTANCE_NAME"
}

delete_vm() {
  require_command yc
  instance_exists || die "VM $YC_INSTANCE_NAME не найдена"

  printf 'Удалить VM %s? Диск помечен auto-delete и тоже будет удален. Введите yes: ' "$YC_INSTANCE_NAME"
  read -r answer
  [[ "$answer" == "yes" ]] || die "удаление отменено"

  yc_do compute instance delete --name "$YC_INSTANCE_NAME"

  if [[ "$YC_USE_STATIC_IP" == "true" && "$YC_DELETE_STATIC_IP_ON_DOWN" == "true" && -n "$YC_STATIC_IP_NAME" ]]; then
    log "Удаляю статический IP $YC_STATIC_IP_NAME"
    yc_do vpc address delete --name "$YC_STATIC_IP_NAME" || true
  fi

  cleanup_infra
}

cleanup_infra() {
  [[ "$YC_CLEANUP_INFRA_ON_DOWN" == "true" ]] || return

  if [[ -z "$YC_SECURITY_GROUP_ID" ]]; then
    log "Удаляю security group $YC_SECURITY_GROUP_NAME"
    yc_do vpc security-group delete --name "$YC_SECURITY_GROUP_NAME" || true
  fi

  if [[ "$YC_CREATE_SUBNET" == "true" ]]; then
    log "Удаляю подсеть $YC_SUBNET_NAME"
    yc_do vpc subnet delete --name "$YC_SUBNET_NAME" || true
  else
    log "Пропускаю удаление подсети $YC_SUBNET_NAME: она внешняя для этого проекта"
  fi

  if [[ "$YC_CREATE_NETWORK" == "true" ]]; then
    log "Удаляю сеть $YC_NETWORK_NAME"
    yc_do vpc network delete --name "$YC_NETWORK_NAME" || true
  else
    log "Пропускаю удаление сети $YC_NETWORK_NAME: она внешняя для этого проекта"
  fi
}

wait_ssh() {
  local ip
  ip="$(instance_ip)"
  local private_key
  private_key="$(expand_path "$YC_SSH_PRIVATE_KEY")"
  [[ -f "$private_key" ]] || die "не найден приватный SSH-ключ: $YC_SSH_PRIVATE_KEY"

  log "Жду SSH на $ip"
  for _ in {1..60}; do
    if ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -i "$private_key" "$YC_SSH_USER@$ip" true >/dev/null 2>&1; then
      log "SSH доступен"
      return
    fi
    sleep 5
  done

  die "SSH не стал доступен за отведенное время"
}

deploy_ansible() {
  require_command ansible-playbook
  ensure_ansible_vars
  local inventory_path
  if [[ "$YC_GENERATED_INVENTORY" = /* ]]; then
    inventory_path="$YC_GENERATED_INVENTORY"
  else
    inventory_path="$ROOT_DIR/$YC_GENERATED_INVENTORY"
  fi
  [[ -f "$inventory_path" ]] || write_inventory "$(instance_ip)"

  log "Устанавливаю Ansible-коллекции"
  ANSIBLE_LOCAL_TEMP="${ANSIBLE_LOCAL_TEMP:-/tmp/ansible-local}" \
    ansible-galaxy collection install -r "$ROOT_DIR/requirements.yml"

  log "Запускаю Ansible"
  ANSIBLE_LOCAL_TEMP="${ANSIBLE_LOCAL_TEMP:-/tmp/ansible-local}" \
    ansible-playbook -i "$inventory_path" "$ROOT_DIR/site.yml"
}

show_status() {
  require_command yc
  if ! instance_exists; then
    log "VM $YC_INSTANCE_NAME не найдена"
    return
  fi

  printf 'VM: %s\n' "$YC_INSTANCE_NAME"
  printf 'Статус: %s\n' "$(instance_status)"
  printf 'Публичный IP: %s\n' "$(instance_ip)"
  printf 'API: http://%s:%s\n' "$(instance_ip)" "$YC_SRT_PROXY_API_PORT"
  printf 'UDP: %s-%s\n' "$YC_SRT_PROXY_UDP_MIN_PORT" "$YC_SRT_PROXY_UDP_MAX_PORT"
}

show_ip() {
  require_command yc
  instance_exists || die "VM $YC_INSTANCE_NAME не найдена"
  instance_ip
}

case "$ACTION" in
  create)
    create_vm
    ;;
  up)
    create_vm
    start_vm
    wait_ssh
    deploy_ansible
    ;;
  start)
    start_vm
    ;;
  stop)
    stop_vm
    ;;
  status)
    show_status
    ;;
  ip)
    show_ip
    ;;
  deploy)
    wait_ssh
    deploy_ansible
    ;;
  delete)
    delete_vm
    ;;
  down|destroy)
    delete_vm
    ;;
  help|-h|--help)
    usage
    ;;
  *)
    usage
    die "неизвестная команда: $ACTION"
    ;;
esac
