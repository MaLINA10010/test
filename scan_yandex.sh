#!/bin/bash

# Скрипт сканирования подсетей Yandex.Cloud
# Находит первый доступный IP в каждой /24 и сразу переходит дальше

SUBNETS=(
  "84.252.128.0/20"
  "89.104.112.0/23"
  "89.169.128.0/18"
  "89.232.188.0/24"
  "89.232.189.0/24"
  "92.255.1.0/24"
  "92.255.3.0/24"
  "92.255.13.0/24"
  "93.77.160.0/19"
  "93.77.168.0/22"
  "111.88.144.0/20"
  "111.88.240.0/20"
  "130.193.32.0/19"
)

TIMEOUT=1        # таймаут пинга (сек)
PING_COUNT=1     # кол-во пакетов
PARALLEL=50      # параллельных пингов
OUTFILE="alive_subnets.txt"

> "$OUTFILE"

# Преобразование IP в число
ip2int() {
  local IFS='.'
  read -r a b c d <<< "$1"
  echo $(( (a << 24) + (b << 16) + (c << 8) + d ))
}

# Преобразование числа в IP
int2ip() {
  local n=$1
  echo "$(( (n >> 24) & 255 )).$(( (n >> 16) & 255 )).$(( (n >> 8) & 255 )).$(( n & 255 ))"
}

# Разбить подсеть на список /24 блоков
expand_to_24() {
  local network=$1
  local ip="${network%/*}"
  local cidr="${network#*/}"

  local ip_int
  ip_int=$(ip2int "$ip")

  local mask=$(( 0xFFFFFFFF << (32 - cidr) & 0xFFFFFFFF ))
  local base=$(( ip_int & mask ))
  local count=$(( 1 << (32 - cidr) ))
  local num_24=$(( count / 256 ))
  [[ $num_24 -lt 1 ]] && num_24=1

  for (( i = 0; i < num_24; i++ )); do
    int2ip $(( base + i * 256 ))
  done
}

echo "============================================="
echo " Сканирование подсетей Yandex.Cloud"
echo " Таймаут: ${TIMEOUT}с | Параллельность: ${PARALLEL}"
echo " Логика: 1 живой в /24 → следующая /24"
echo "============================================="
echo ""

total_subnets=${#SUBNETS[@]}
current=0

for subnet in "${SUBNETS[@]}"; do
  current=$((current + 1))
  echo "[$current/$total_subnets] Подсеть: $subnet"

  mapfile -t blocks < <(expand_to_24 "$subnet")
  block_total=${#blocks[@]}
  block_num=0

  for block_base in "${blocks[@]}"; do
    block_num=$((block_num + 1))
    block_label="${block_base}/24"

    echo -n "  -> $block_label ($block_num/$block_total) ... "

    # Флаг-файл: если появился — значит нашли живого
    flag="/tmp/scan_found_$$_${block_num}"
    rm -f "$flag"

    base_int=$(ip2int "$block_base")

    for host in $(seq 1 254); do
      # Если уже нашли — не запускаем новые пинги
      [[ -f "$flag" ]] && break

      ip=$(int2ip $((base_int + host)))

      (
        if ping -W "$TIMEOUT" -c "$PING_COUNT" "$ip" &>/dev/null; then
          # Атомарно создаём флаг (первый нашедший)
          if [[ ! -f "$flag" ]]; then
            echo "$ip" > "$flag"
          fi
        fi
      ) &

      # Ограничиваем параллельность
      while (( $(jobs -rp | wc -l) >= PARALLEL )); do
        # Проверяем флаг и во время ожидания
        [[ -f "$flag" ]] && break
        sleep 0.05
      done

      [[ -f "$flag" ]] && break
    done

    # Убиваем все оставшиеся фоновые пинги этого блока
    jobs -rp | xargs -r kill 2>/dev/null
    wait 2>/dev/null

    if [[ -f "$flag" ]]; then
      found_ip=$(cat "$flag")
      echo "[+] $found_ip — доступен → дальше"
      echo "$block_label  первый_ответ: $found_ip" >> "$OUTFILE"
      rm -f "$flag"
    else
      echo "[-] пусто"
    fi
  done

  echo ""
done

echo "============================================="
echo " Готово! Результаты: $OUTFILE"
total=$(wc -l < "$OUTFILE")
echo " /24 блоков с живыми хостами: $total"
echo "============================================="
