#!/usr/bin/env bash
#
# curl -sSL https://raw.githubusercontent.com/marcelofmatos/scripts/main/certs/check_cert_tls.sh | HOST=exemplo.com bash
#
# curl -sSL https://raw.githubusercontent.com/marcelofmatos/scripts/main/certs/check_cert_tls.sh > check_cert_tls.sh; bash check_cert_tls.sh exemplo.com
#
# Script: check_cert_tls.sh
# Descrição: valida um endpoint TLS contra as exigências dos navegadores/clientes
#   modernos e, se falhar, detecta o servidor e sugere a correção.
#   Checa: cadeia intermediária completa/na ordem, SAN cobrindo o host,
#          assinatura != SHA-1, chave RSA >= 2048, validade.
# Dependências: openssl, timeout (coreutils), awk, sed, grep
#
# Variáveis de ambiente disponíveis (ou argumentos posicionais host[:porta] [sni]):
#   HOST  - Host a testar (aceita host:porta)
#   PORT  - Porta TLS (padrão: 443)
#   SNI   - Nome enviado no SNI (padrão: HOST)
#
# Exemplos de uso:
#   ./check_cert_tls.sh exemplo.com
#   ./check_cert_tls.sh exemplo.com:8443 outro.exemplo.com
#   ./check_cert_tls.sh incomplete-chain.badssl.com
#   HOST=exemplo.com PORT=443 SNI=exemplo.com ./check_cert_tls.sh
#   curl -sSL https://raw.githubusercontent.com/marcelofmatos/scripts/main/certs/check_cert_tls.sh | HOST=exemplo.com:8443 bash
set -u

# aceita env (HOST/PORT/SNI) com fallback para os argumentos posicionais
HOST="${HOST:-${1:-}}"
PORT="${PORT:-${2:-}}"
SNI="${SNI:-${3:-}}"
# permite "host:porta" tambem no HOST/1o arg
case "$HOST" in *:*) [ -z "$PORT" ] && PORT="${HOST##*:}"; HOST="${HOST%%:*}";; esac
[ -z "$PORT" ] && PORT=443
[ -z "$SNI" ] && SNI="$HOST"
if [ -z "$HOST" ]; then
  echo "uso: $0 host[:porta] [sni]"
  echo "     HOST=host [PORT=443] [SNI=host] $0"
  echo "     curl -sSL https://raw.githubusercontent.com/marcelofmatos/scripts/main/certs/check_cert_tls.sh | HOST=host [PORT=443] bash"
  exit 1
fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# flags de falha (para direcionar a sugestao)
F_NOSAN=0; F_SANHOST=0; F_SHA1=0; F_WEAKKEY=0; F_EXPIRED=0; F_NOTYET=0; F_INCOMPLETE=0; F_CHAINORDER=0
FAIL=0

echo "== Alvo: $HOST:$PORT  (SNI: $SNI) =="

if ! echo | timeout 15 openssl s_client -connect "$HOST:$PORT" -servername "$SNI" -showcerts >"$TMP/raw" 2>"$TMP/err"; then
  echo "[ERRO] nao conectou em $HOST:$PORT"; sed -n '1,5p' "$TMP/err"; exit 2
fi
awk 'BEGIN{n=0} /-----BEGIN CERTIFICATE-----/{n++} {print > "'"$TMP"'/c" n ".pem"}' "$TMP/raw"
NCERTS=$(grep -c -- '-----BEGIN CERTIFICATE-----' "$TMP/raw")
LEAF="$TMP/c1.pem"
[ -s "$LEAF" ] || { echo "[ERRO] servidor nao enviou certificado"; exit 2; }
echo "Certificados enviados pelo servidor: $NCERTS"

# ---- identifica o servidor (header Server:) ----
SRV=$(curl -sk -m 15 -I "https://$HOST:$PORT" --resolve "$SNI:$PORT:$HOST" 2>/dev/null | awk -F': ' 'tolower($1)=="server"{print $2}' | tr -d '\r')
[ -z "$SRV" ] && SRV=$(curl -sk -m 15 -I "https://$HOST:$PORT" 2>/dev/null | awk -F': ' 'tolower($1)=="server"{print $2}' | tr -d '\r')
SRV_LC=$(printf '%s' "$SRV" | tr 'A-Z' 'a-z')

echo; echo "---- Folha (leaf) ----"
SUBJ=$(openssl x509 -in "$LEAF" -noout -subject | sed 's/^subject=//')
ISS=$(openssl x509 -in "$LEAF" -noout -issuer | sed 's/^issuer=//')
SIG=$(openssl x509 -in "$LEAF" -noout -text | grep -m1 'Signature Algorithm' | sed 's/.*: //')
SAN=$(openssl x509 -in "$LEAF" -noout -ext subjectAltName 2>/dev/null | grep -i dns | tr -d ' ')
NOTAFTER=$(openssl x509 -in "$LEAF" -noout -enddate | sed 's/notAfter=//')
NOTBEFORE=$(openssl x509 -in "$LEAF" -noout -startdate | sed 's/notBefore=//')
KEYBITS=$(openssl x509 -in "$LEAF" -noout -text | grep -m1 'Public-Key' | grep -o '[0-9]\+')
KEYALG=$(openssl x509 -in "$LEAF" -noout -text | grep -m1 'Public Key Algorithm' | sed 's/.*: //')
echo "Subject : $SUBJ"
echo "Issuer  : $ISS"
echo "Assin.  : $SIG"
echo "SAN     : ${SAN:-<nenhum>}"
echo "Validade: $NOTBEFORE  ->  $NOTAFTER"
echo "Chave   : ${KEYALG:-?} ${KEYBITS:-?} bits"
echo "Servidor: ${SRV:-<nao revelado no header>}"

echo; echo "---- Veredito (navegadores/clientes modernos) ----"
if [ -z "$SAN" ]; then echo "X SEM SAN - rejeitado (nome invalido); SAN e obrigatorio, o CN nao e mais aceito"; F_NOSAN=1; FAIL=1
else
  if echo "$SAN" | tr ',' '\n' | sed 's/DNS://' | grep -qiE "^\*?\.?${SNI//./\\.}$|^${SNI//./\\.}$|^\*\.${SNI#*.}$"; then
     echo "OK SAN cobre $SNI"
  else echo "! SAN nao cobre '$SNI' -> $SAN"; F_SANHOST=1; FAIL=1; fi
fi
case "$SIG" in *sha1*|*SHA1*) echo "X Assinatura SHA-1 - rejeitada por clientes modernos"; F_SHA1=1; FAIL=1;; *) echo "OK Assinatura ($SIG)";; esac
case "$KEYALG" in
  *rsa*|*RSA*) if [ -n "$KEYBITS" ] && [ "$KEYBITS" -lt 2048 ] 2>/dev/null; then echo "X Chave RSA ${KEYBITS}b < 2048"; F_WEAKKEY=1; FAIL=1; else echo "OK Chave RSA ${KEYBITS}b"; fi;;
  *)          echo "OK Chave $KEYALG ${KEYBITS}b";;
esac
# o proprio openssl compara as datas (date -d nao existe no busybox/macOS)
START_ISO=$(openssl x509 -in "$LEAF" -noout -dateopt iso_8601 -startdate 2>/dev/null | sed 's/notBefore=//')
NOW_ISO=$(date -u '+%Y-%m-%d %H:%M:%SZ')
if ! openssl x509 -in "$LEAF" -noout -checkend 0 >/dev/null; then echo "X EXPIRADO em $NOTAFTER"; F_EXPIRED=1; FAIL=1
elif [ -z "$START_ISO" ]; then echo "? Inicio da validade nao verificado (openssl sem -dateopt); nao expirado"
elif [[ "$START_ISO" > "$NOW_ISO" ]]; then echo "X AINDA NAO VALIDO - comeca em $NOTBEFORE"; F_NOTYET=1; FAIL=1
else echo "OK Dentro da validade"; fi

echo; echo "---- Cadeia servida ----"
if [ "$NCERTS" -le 1 ]; then
  echo "X Servidor enviou SO a folha - faltam os intermediarios."
  echo "  (Alguns clientes buscam o intermediario via AIA; muitos NAO - em maquina limpa falha.)"
  F_INCOMPLETE=1; FAIL=1
else
  cat "$TMP"/c[2-9].pem >"$TMP/inter.pem" 2>/dev/null
  if openssl verify -untrusted "$TMP/inter.pem" "$LEAF" >/dev/null 2>&1; then
     echo "OK Cadeia servida encadeia ate uma raiz confiavel ($NCERTS certs, na ordem)."
  else
     echo "! Os $NCERTS certs servidos NAO fecham ate uma raiz - ordem errada ou intermediario trocado/faltando."
     openssl verify -untrusted "$TMP/inter.pem" "$LEAF" 2>&1 | sed 's/^/     /'
     F_CHAINORDER=1; FAIL=1
  fi
fi

echo; echo "---- AIA ----"
openssl x509 -in "$LEAF" -noout -text | grep -A1 'Authority Information Access' | sed 's/^/  /' || true

# ---------- SUGESTAO DE CORRECAO ----------
if [ "$FAIL" != 0 ]; then
  echo; echo "========================================"
  echo "   COMO CORRIGIR"
  echo "========================================"

  # problemas do PROPRIO certificado (reemissao - independe do servidor)
  if [ "$F_NOSAN" = 1 ] || [ "$F_SANHOST" = 1 ] || [ "$F_SHA1" = 1 ] || [ "$F_WEAKKEY" = 1 ] || [ "$F_EXPIRED" = 1 ] || [ "$F_NOTYET" = 1 ]; then
    echo "[Certificado] precisa REEMITIR (nao e config de servidor):"
    [ "$F_NOSAN" = 1 ]   && echo "  - Gerar CSR COM subjectAltName (SAN) incluindo $SNI. O CN sozinho nao basta."
    [ "$F_SANHOST" = 1 ] && echo "  - Reemitir incluindo '$SNI' no SAN (ou usar o host que esta no SAN)."
    [ "$F_SHA1" = 1 ]    && echo "  - Reemitir com assinatura SHA-256 (nunca SHA-1)."
    [ "$F_WEAKKEY" = 1 ] && echo "  - Gerar nova chave RSA >= 2048 (ou ECDSA P-256) e reemitir."
    [ "$F_EXPIRED" = 1 ] && echo "  - Renovar: expirou em $NOTAFTER."
    [ "$F_NOTYET" = 1 ]  && echo "  - Validade so comeca em $NOTBEFORE: conferir relogio do servidor/da CA ou reemitir."
    echo "  CSR com SAN (exemplo):"
    echo "    openssl req -new -newkey rsa:2048 -nodes -keyout $SNI.key -out $SNI.csr \\"
    echo "      -subj \"/CN=$SNI\" -addext \"subjectAltName=DNS:$SNI\""
    echo
  fi

  # cadeia incompleta / fora de ordem -> correcao por SERVIDOR
  if [ "$F_INCOMPLETE" = 1 ] || [ "$F_CHAINORDER" = 1 ]; then
    echo "[Cadeia] o servidor precisa ENTREGAR a cadeia completa (folha + intermediarios, folha primeiro)."
    echo "Servidor detectado: ${SRV:-desconhecido}"
    case "$SRV_LC" in
      *apache*)
        echo "  >> Apache httpd:"
        echo "     1) Montar o fullchain (folha + intermediarios, nessa ordem):"
        echo "        cat servidor.crt intermediario.crt [raiz.crt] > fullchain.crt"
        echo "     2) Apache >= 2.4.8: apontar SSLCertificateFile para o fullchain:"
        echo "        SSLCertificateFile    /caminho/fullchain.crt"
        echo "        SSLCertificateKeyFile /caminho/servidor.key"
        echo "        (Apache <= 2.4.7: usar SSLCertificateChainFile /caminho/intermediario.crt)"
        echo "     3) apachectl configtest && systemctl reload apache2  (ou httpd)"
        ;;
      *nginx*)
        echo "  >> nginx:"
        echo "     1) ssl_certificate DEVE ser o fullchain (folha + intermediarios concatenados, folha primeiro):"
        echo "        cat servidor.crt intermediario.crt > fullchain.crt"
        echo "        ssl_certificate     /caminho/fullchain.crt;"
        echo "        ssl_certificate_key /caminho/servidor.key;"
        echo "     2) nginx -t && systemctl reload nginx"
        ;;
      *caddy*)
        echo "  >> Caddy: normalmente resolve sozinho (ACME). Se usa cert manual,"
        echo "     aponte 'tls /caminho/fullchain.crt /caminho/servidor.key' com a cadeia completa."
        ;;
      *traefik*)
        echo "  >> Traefik: prefira um certResolver ACME (Let's Encrypt) que ja entrega fullchain."
        echo "     Se cert manual no dynamic config, o certFile deve conter folha + intermediarios."
        ;;
      *iis*|*microsoft*)
        echo "  >> IIS/Windows: instalar os intermediarios na loja 'Autoridades de Certificacao Intermediarias'"
        echo "     (import do .p7b/.cer da CA) e rebindar o cert no site. O IIS monta a cadeia pela loja."
        ;;
      *haproxy*)
        echo "  >> HAProxy: o .pem do bind deve ter folha + intermediarios + chave concatenados:"
        echo "     cat servidor.crt intermediario.crt servidor.key > bundle.pem ; depois reload."
        ;;
      *)
        echo "  >> Servidor nao identificado pelo header. Regra geral:"
        echo "     montar fullchain (folha + intermediarios, folha primeiro) e apontar o cert para ele."
        echo "     cat servidor.crt intermediario.crt > fullchain.crt"
        ;;
    esac
    echo
    echo "  [Alternativa rapida] Poe Traefik/Caddy na FRENTE (ACME):"
    echo "     ele gera e serve a cadeia completa automaticamente e resolve de vez,"
    echo "     sem mexer no servidor atual."
  fi
fi

echo
if [ "$FAIL" = 0 ]; then echo "RESULTADO: OK - cadeia/cert validos para clientes modernos."; else echo "RESULTADO: FALHA - clientes modernos vao recusar (ver itens acima)."; fi
exit $FAIL
