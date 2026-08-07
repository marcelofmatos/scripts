# atualiza servicos no manager

docker service ls --format '{{.Name}}\t{{.Replicas}}' \
  | awk -F'\t' '$2 != "0/0" {print $1}' \
  | while read -r svc; do
      echo "==> Atualizando: $svc"
      docker service update --force --detach=false "$svc"
      sleep 2
    done
