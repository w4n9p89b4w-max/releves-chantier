#!/usr/bin/env bash
# Accès à distance au tableau de bord du Raspberry (Cockpit) : https://pi.fayetcardoso.fr
# À lancer sur le Pi :  bash ~/releves-chantier/acces-pi-distance.sh
# Sécurité : le script REFUSE de continuer si l'adresse n'est pas protégée par Cloudflare Access
# (sinon n'importe qui pourrait essayer de se connecter au Pi). Copie du fichier cloudflared avant,
# vérification, et retour à l'ancien fichier si quoi que ce soit échoue (Relevés, Prospect et budget ne sont jamais coupés).
set -u
HOTE="${1:-pi.fayetcardoso.fr}"

echo "1/4 Vérification de la protection Cloudflare Access sur $HOTE…"
LOC="$(curl -sS -o /dev/null -w '%{redirect_url}' --max-time 15 "https://$HOTE/" 2>/dev/null || true)"
if ! printf '%s' "$LOC" | grep -q 'cloudflareaccess.com'; then
  echo "STOP : https://$HOTE n'est pas (encore) protégée par Cloudflare Access."
  echo "Créez d'abord l'application Access pour $HOTE (et l'enregistrement DNS), attendez 1 minute, puis relancez."
  exit 1
fi
echo "   OK, protégée (page de connexion Cloudflare)."

echo "2/4 Réglage de Cockpit pour passer par le tunnel…"
if ! systemctl list-unit-files cockpit.socket >/dev/null 2>&1; then echo "STOP : Cockpit n'est pas installé (sudo apt install -y cockpit)"; exit 1; fi
ORIG="https://$HOTE wss://$HOTE"
for ip in $(hostname -I); do case "$ip" in *:*) ;; *) ORIG="$ORIG https://$ip:9090 wss://$ip:9090";; esac; done
ORIG="$ORIG https://$(hostname).local:9090 wss://$(hostname).local:9090 https://localhost:9090 wss://localhost:9090"
sudo mkdir -p /etc/cockpit
printf '[WebService]\nOrigins = %s\nProtocolHeader = X-Forwarded-Proto\n' "$ORIG" | sudo tee /etc/cockpit/cockpit.conf >/dev/null
sudo systemctl restart cockpit.socket cockpit.service 2>/dev/null || sudo systemctl restart cockpit.socket
echo "   OK."

echo "3/4 Ajout de $HOTE dans le tunnel Cloudflare…"
CFG=""
for f in /etc/cloudflared/config.yml /etc/cloudflared/config.yaml "$HOME/.cloudflared/config.yml" "$HOME/.cloudflared/config.yaml"; do
  if sudo test -f "$f"; then CFG="$f"; break; fi
done
SVC="$(systemctl list-unit-files --type=service --no-legend 2>/dev/null | awk '/^cloudflared/{print $1; exit}')"
if [ -z "$CFG" ]; then echo "STOP : fichier de config cloudflared introuvable"; exit 1; fi
if sudo grep -q "hostname:[[:space:]]*$HOTE" "$CFG"; then
  echo "   Déjà présent dans $CFG."
else
  if ! sudo grep -q "http_status:404" "$CFG"; then echo "STOP : pas de règle finale http_status:404 dans $CFG"; exit 1; fi
  SAUVE="$CFG.avant-pi-$(date +%Y%m%d-%H%M%S)"
  sudo cp "$CFG" "$SAUVE"
  sudo awk -v h="$HOTE" '
    !fait && /^[[:space:]]*-[[:space:]]*service:[[:space:]]*http_status:404/ {
      match($0, /^[[:space:]]*/); ind = substr($0, 1, RLENGTH)
      print ind "- hostname: " h
      print ind "  service: https://localhost:9090"
      print ind "  originRequest:"
      print ind "    noTLSVerify: true"
      fait = 1
    }
    { print }' "$SAUVE" | sudo tee "$CFG" >/dev/null
  remettre() { sudo cp "$SAUVE" "$CFG"; [ -n "$SVC" ] && sudo systemctl restart "$SVC"; }
  if command -v cloudflared >/dev/null && ! sudo cloudflared tunnel --config "$CFG" ingress validate >/dev/null 2>&1; then
    remettre; echo "STOP : la vérification a échoué, ancien fichier remis ($SAUVE)"; exit 1
  fi
  if [ -z "$SVC" ]; then echo "Ajouté dans $CFG, mais service cloudflared introuvable : redémarrer cloudflared à la main"; exit 1; fi
  sudo systemctl restart "$SVC"; sleep 5
  if ! systemctl is-active --quiet "$SVC"; then remettre; echo "STOP : cloudflared n'a pas redémarré, ancien fichier remis, rien n'est coupé"; exit 1; fi
  echo "   OK (copie de l'ancien fichier : $SAUVE)."
fi

echo "4/4 Vérification…"
sleep 3
LOC="$(curl -sS -o /dev/null -w '%{redirect_url}' --max-time 15 "https://$HOTE/" 2>/dev/null || true)"
if printf '%s' "$LOC" | grep -q 'cloudflareaccess.com'; then
  echo
  echo "C'EST PRÊT : ouvrez https://$HOTE (code reçu par mail, puis nom et mot de passe du Raspberry)."
else
  echo "Attention : la protection Access ne répond plus comme prévu. Vérifiez l'application Access de $HOTE."
fi
