#!/usr/bin/env bash
#
# Script: run_tests.sh
# Descrição: testes de regressão do check_cert_tls.sh. Gera certificados
#   autoassinados num diretório temporário e sobe um openssl s_server local
#   para cada caso (válido com só a folha, expirado, ainda não válido).
# Dependências: openssl 3.x, bash
#
# Uso: ./certs/tests/run_tests.sh
#
D="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$D/../check_cert_tls.sh"
W="$(mktemp -d)"; SPID=""
trap '[ -n "$SPID" ] && kill "$SPID" 2>/dev/null; rm -rf "$W"' EXIT
PASS=0; FAILN=0

mkcert() { # nome, opcoes de data
  openssl req -x509 -key "$W/k.pem" -out "$W/$1.pem" -subj /CN=localhost \
    -addext subjectAltName=DNS:localhost "${@:2}" 2>/dev/null
}
openssl genrsa -out "$W/k.pem" 2048 2>/dev/null
mkcert valid -days 30
mkcert expired -not_before 20200101000000Z -not_after 20210101000000Z
mkcert future -not_before 20300101000000Z -not_after 20310101000000Z

# date sem suporte a -d (como busybox/macOS)
mkdir "$W/fakebin"
printf '#!/bin/sh\nfor a; do [ "$a" = "-d" ] && { echo "date: invalid option -- d" >&2; exit 1; }; done\nexec %s "$@"\n' \
  "$(command -v date)" >"$W/fakebin/date"
chmod +x "$W/fakebin/date"

serve() { # cert, porta
  openssl s_server -accept "$2" -cert "$W/$1.pem" -key "$W/k.pem" -quiet -www >/dev/null 2>&1 &
  SPID=$!; sleep 0.7
}
stop() { kill "$SPID" 2>/dev/null; wait "$SPID" 2>/dev/null; SPID=""; }
check() { # nome, texto esperado, saida
  if grep -qF -- "$2" <<<"$3"; then echo "PASS: $1"; PASS=$((PASS+1))
  else echo "FAIL: $1 (esperava: $2)"; FAILN=$((FAILN+1)); fi
}

serve valid 18443
OUT=$(HOST=localhost PORT=18443 bash "$SCRIPT" 2>&1); stop
check "valido: conta 1 cert" "Certificados enviados pelo servidor: 1" "$OUT"
check "valido: so a folha detectado" "Servidor enviou SO a folha" "$OUT"
check "valido: dentro da validade" "OK Dentro da validade" "$OUT"

serve expired 18444
OUT=$(PATH="$W/fakebin:$PATH" HOST=localhost PORT=18444 bash "$SCRIPT" 2>&1); stop
check "expirado com date sem -d: detecta" "X EXPIRADO" "$OUT"

serve future 18445
OUT=$(HOST=localhost PORT=18445 bash "$SCRIPT" 2>&1); stop
check "futuro: ainda nao valido" "X AINDA NAO VALIDO" "$OUT"

echo "== $PASS passed, $FAILN failed"
[ "$FAILN" = 0 ]
