#!/bin/sh
# Протокол тестирования X-Forwarded-For
# Запускается внутри контейнера xff_client (172.28.0.50 — "внешний пользователь")
# Доступ только к frontend-сети: видит nginx1 (172.28.0.11) и nginx2 (172.28.0.12)
# nginx3 и app недоступны напрямую — только через цепочку nginx.

GREEN='\033[0;32m'
RED='\033[0;31m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

NGINX1="http://172.28.0.11"
NGINX2="http://172.28.0.12"

pass() { printf "  ${GREEN}✅ PASS${RESET} %s\n" "$1"; }
fail() { printf "  ${RED}❌ FAIL${RESET} %s\n" "$1"; FAILED=$((FAILED+1)); }
header() { printf "\n${BOLD}${CYAN}══════════════════════════════════════════${RESET}\n${BOLD} %s${RESET}\n${CYAN}══════════════════════════════════════════${RESET}\n" "$1"; }

FAILED=0

# Ждём пока nginx поднимется
printf "Ожидание nginx...\n"
for i in $(seq 1 15); do
  curl -sf "$NGINX1/" > /dev/null 2>&1 && break
  sleep 1
done

# ─────────────────────────────────────────────────────────────
# Функция: выполнить запрос, вывести результат, проверить XFF
# $1 — URL
# $2 — ожидаемый X-Forwarded-For (точное совпадение)
# $3 — описание теста
# $4 — (опционально) заголовок для подделки "-H X-Forwarded-For: ..."
# ─────────────────────────────────────────────────────────────
run_test() {
  URL="$1"
  EXPECTED_XFF="$2"
  DESC="$3"
  EXTRA_HEADER="$4"

  printf "\n${BOLD}Тест: %s${RESET}\n" "$DESC"
  printf "  URL: %s\n" "$URL"
  [ -n "$EXTRA_HEADER" ] && printf "  Отправляем заголовок: %s\n" "$EXTRA_HEADER"

  if [ -n "$EXTRA_HEADER" ]; then
    RESPONSE=$(curl -sf -H "$EXTRA_HEADER" "$URL" 2>&1)
  else
    RESPONSE=$(curl -sf "$URL" 2>&1)
  fi

  if [ $? -ne 0 ]; then
    fail "curl завершился с ошибкой: $RESPONSE"
    return
  fi

  XFF=$(echo "$RESPONSE" | grep -o '"X-Forwarded-For": *"[^"]*"' | head -1 | sed 's/.*": *"//;s/"//')
  REMOTE=$(echo "$RESPONSE" | grep -o '"REMOTE_ADDR": *"[^"]*"' | head -1 | sed 's/.*": *"//;s/"//')
  CHAIN=$(echo "$RESPONSE" | grep -o '"full_chain": *"[^"]*"' | head -1 | sed 's/.*": *"//;s/"//')

  printf "  X-Forwarded-For : ${BOLD}%s${RESET}\n" "$XFF"
  printf "  REMOTE_ADDR     : %s\n"                 "$REMOTE"
  printf "  full_chain      : ${CYAN}%s${RESET}\n"  "$CHAIN"

  if [ "$XFF" = "$EXPECTED_XFF" ]; then
    pass "X-Forwarded-For совпадает с ожидаемым"
  else
    fail "Ожидали: '$EXPECTED_XFF'  |  Получили: '$XFF'"
  fi
}

# ─────────────────────────────────────────────────────────────
#  БЛОК 1 — Корректная передача цепочки
# ─────────────────────────────────────────────────────────────
header "БЛОК 1: Корректное формирование цепочки"

run_test "$NGINX1/"       "172.28.0.50"                                  "1 хоп:  nginx1 → app"
run_test "$NGINX2/"       "172.28.0.50"                                  "1 хоп:  nginx2 → app"
run_test "$NGINX1/via2/"  "172.28.0.50, 172.29.0.11"                     "2 хопа: nginx1 → nginx2 → app"
run_test "$NGINX2/via3/"  "172.28.0.50, 172.29.0.12"                     "2 хопа: nginx2 → nginx3 → app"
run_test "$NGINX1/via23/" "172.28.0.50, 172.29.0.11, 172.29.0.12"        "3 хопа: nginx1 → nginx2 → nginx3 → app"

# ─────────────────────────────────────────────────────────────
#  БЛОК 2 — Защита от подделки X-Forwarded-For
# ─────────────────────────────────────────────────────────────
header "БЛОК 2: Защита от подделки (anti-spoofing)"

run_test "$NGINX1/"       "172.28.0.50"                                  \
  "Подделка 1 хоп — nginx1 сбрасывает поддельный XFF"                   \
  "X-Forwarded-For: 1.1.1.1, 9.9.9.9"

run_test "$NGINX2/"       "172.28.0.50"                                  \
  "Подделка 1 хоп — nginx2 сбрасывает поддельный XFF"                   \
  "X-Forwarded-For: 10.0.0.1"

run_test "$NGINX1/via2/"  "172.28.0.50, 172.29.0.11"                     \
  "Подделка 2 хопа — поддельный IP не попадает в цепочку"               \
  "X-Forwarded-For: 1.1.1.1"

run_test "$NGINX1/via23/" "172.28.0.50, 172.29.0.11, 172.29.0.12"        \
  "Подделка 3 хопа — поддельный IP не попадает в цепочку"               \
  "X-Forwarded-For: 1.1.1.1, 2.2.2.2, 3.3.3.3"

# ─────────────────────────────────────────────────────────────
#  БЛОК 3 — nginx3 недоступен напрямую из frontend
# ─────────────────────────────────────────────────────────────
header "БЛОК 3: Изоляция nginx3"

printf "\n${BOLD}Тест: Прямой запрос к nginx3 (172.29.0.13) из frontend-сети${RESET}\n"
printf "  Ожидаем: соединение отклонено (нет маршрута из frontend в proxy_net)\n"
curl -sf --max-time 3 "http://172.29.0.13/" > /dev/null 2>&1
if [ $? -ne 0 ]; then
  pass "nginx3 недоступен напрямую из пользовательской сети"
else
  fail "nginx3 ДОСТУПЕН напрямую — нарушена изоляция сети"
fi

# ─────────────────────────────────────────────────────────────
#  Итог
# ─────────────────────────────────────────────────────────────
header "ИТОГ"
TOTAL=9
PASSED=$((TOTAL - FAILED))
printf "\n  Пройдено: ${GREEN}${BOLD}%d/%d${RESET}\n" "$PASSED" "$TOTAL"
if [ "$FAILED" -eq 0 ]; then
  printf "  ${GREEN}${BOLD}Все тесты прошли успешно ✅${RESET}\n\n"
else
  printf "  ${RED}${BOLD}Провалено: %d ❌${RESET}\n\n" "$FAILED"
  exit 1
fi
