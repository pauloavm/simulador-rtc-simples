#!/usr/bin/env bash
# Prepara uma VM Ubuntu (Oracle Cloud Always Free, Ampere A1/ARM) para rodar as calculadoras.
# Uso, dentro da VM:  bash setup-vps.sh
set -euo pipefail

echo ">> Atualizando pacotes e instalando Docker"
sudo apt-get update -y
sudo apt-get upgrade -y
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker "$USER"

echo ">> Liberando as portas 80 e 443 no firewall interno da imagem Ubuntu da Oracle"
# As imagens Ubuntu da Oracle vêm com regras iptables que bloqueiam tudo além do SSH.
sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 80 -j ACCEPT
sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 443 -j ACCEPT
sudo apt-get install -y netfilter-persistent
sudo netfilter-persistent save

echo ">> Criando 2 GB de swap (folga para o build Maven)"
if [ ! -f /swapfile ]; then
  sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
  sudo mkswap /swapfile && sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
fi

echo ">> Pronto. Saia e entre de novo no SSH (para o grupo docker valer) e siga docs/DEPLOY-ORACLE.md"
