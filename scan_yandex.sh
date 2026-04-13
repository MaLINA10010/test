#!/bin/bash

# Скрипт сканирования подсетей Yandex.Cloud
# 1 живой хост в /24 → следующая /24

SUBNETS=(
  "31.44.8.0/21"
  "31.44.9.0/24"
  "37.230.172.0/22"
  "46.21.244.0/22"
  "51.250.0.0/17"
  "51.250.48.0/24"
  "51.250.50.0/23"
  "51.250.54.0/23"
  "51.250.112.0/21"
  "51.250.120.0/22"
  "51.250.126.0/24"
  "62.84.112.0/20"
  "84.201.128.0/18"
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
  "158.160.0.0/16"
  "185.206.164.0/22"
  "193.32.216.0/22"
  "194.247.51.0/24"
  "213.165.192.0/19"
  "213.165.196.0/22"
  "213.165.200.0/21"
  "217.28.224.0/20"
)

TIMEOUT=1
PARALLEL=10
OUTFILE="alive_subnets.txt"

> "$OUTFILE"

ip2int() {
  local IFS='.'
  read -r a b c d <<< "$1"
  echo $(( (a << 24) + (b << 16) + (c << 8) + d ))
}

int2ip() {
  local n=$1
  echo "$(( (n >> 24) & 255 )).$(( (n >> 16) & 255 )).$(( (n >> 8) & 255 )).$(( n & 255 ))"
}

expand_to_24() {
  local ip="${1%/*}"
  local cidr="${1#*/}"
  local ip_int=$(ip2int "$ip")
  local mask=$(( 0xFFFFFFFF << (32 - cidr) & 0xFFFFFFFF ))
  local base=$(( ip_int & mask ))
  local num_24=$(( (1 << (32 - cidr)) / 256 ))
  [[ $num_24 -lt 1 ]] && num_24=1
  for (( i = 0; i < num_24; i++ )); do
    int2ip $(( base + i * 256 ))
  done
}

# Убить все дочерние процессы текущего скрипта
kill_children() {
  local pids
  pids=$(jobs -rp 2>/dev/null)
  if [[ -n "$pids" ]]; then
    # Убиваем subshells и их дочерние ping
    for p in $pids; do
      kill -TERM -- -"$p" 2>/dev/null || kill -TERM "$p" 2>/dev/null
      # Убиваем дочерних ping напрямую
      pkill -TERM -P "$p" 2>/dev/null
    done
    wait 2>/dev/null
  fi
}

# Сканируем один /24 блок: возвращает первый живой IP или пусто
scan_block() {
  local block_base=$1
  local base_int=$(ip2int "$block_base")
  local flag="./scan_flag_$$"
  local ip_file="./scan_ip_$$"
  rm -f "$flag" "$ip_file"

  local running=0

  for host in $(seq 1 254); do
    [[ -f "$flag" ]] && break

    local ip=$(int2ip $((base_int + host)))

    # Запускаем ping в подпроцессе
    {
      ping -W "$TIMEOUT" -c 1 "$ip" &>/dev/null && \
        echo "$ip" > "$ip_file" && touch "$flag"
    } &

    running=$((running + 1))

    # Ждём когда освободится слот
    if (( running >= PARALLEL )); then
      # Ждём любой один процесс
      wait -n 2>/dev/null
      running=$((running - 1))
      [[ -f "$flag" ]] && break
    fi
  done

  # Убиваем ВСЕ оставшиеся фоновые
  kill_children

  if [[ -f "$flag" ]]; then
    cat "$ip_file" 2>/dev/null
    rm -f "$flag" "$ip_file"
    return 0
  else
    rm -f "$flag" "$ip_file"
    return 1
  fi
}

trap 'kill_children; rm -f ./scan_flag_$$ ./scan_ip_$$; exit' INT TERM

echo "============================================="
echo " Сканирование подсетей Yandex.Cloud"
echo " Таймаут: ${TIMEOUT}с | Параллельность: ${PARALLEL}"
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
    echo -n "  -> ${block_base}/24 ($block_num/$block_total) ... "

    result=$(scan_block "$block_base")

    if [[ -n "$result" ]]; then
      echo "[+] $result → дальше"
      echo "${block_base}/24  $result" >> "$OUTFILE"
    else
      echo "[-] пусто"
    fi
  done

  echo ""
done

echo "============================================="
echo " Готово! Результаты: $OUTFILE"
total=$(wc -l < "$OUTFILE")
echo " Живых /24 блоков: $total"
echo "============================================="
