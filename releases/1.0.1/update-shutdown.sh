#!/bin/bash

VERSION="1.0.1"

if [ "${1:-}" = "--version" ]; then
    echo "SECURDEV - TuxNux Update v$VERSION"
    exit 0
fi

export DEBIAN_FRONTEND=noninteractive
exec >> /var/log/update-shutdown.log 2>&1

echo "========================================"
echo "SECURDEV - TuxNux Update"
echo "Version : $VERSION"
echo "Début : $(date)"

RESULTAT=0
PLYMOUTH_ACTIF=0
MESSAGE_PRECEDENT=""

# Attente de Plymouth
for ((i=0; i<10; i++)); do
    if plymouth --ping; then
        break
    fi
    sleep 0.5
done

if plymouth --ping; then
    echo "[PLYMOUTH] Service disponible."
    PLYMOUTH_ACTIF=1
    plymouth change-mode --updates
else
    echo "[PLYMOUTH] Service indisponible."
fi

# Gestion de la progression graphique
progression() {
    local POURCENTAGE="$1"
    local MESSAGE="$2"

    echo "[PROGRESSION] $POURCENTAGE% - $MESSAGE"

    if [ "$PLYMOUTH_ACTIF" -eq 1 ]; then
        if [ -n "$MESSAGE_PRECEDENT" ]; then
            plymouth hide-message --text="$MESSAGE_PRECEDENT"
        fi

        plymouth system-update --progress="$POURCENTAGE"
        plymouth display-message --text="$MESSAGE"

        MESSAGE_PRECEDENT="$MESSAGE"
    fi
}

progression 0 "TuxNux Update v$VERSION - Préparation de la maintenance..."

# Vérification de la connexion Internet
echo "[RESEAU] Vérification de la connexion Internet..."

if ! curl -fsS --connect-timeout 3 --max-time 5 \
    https://connectivity-check.ubuntu.com/ \
    -o /dev/null; then

    echo "[RESEAU] Connexion Internet indisponible."
    echo "[RESEAU] Maintenance reportée."

    progression 100 "Internet indisponible - Maintenance reportée."

    echo "Fin : $(date)"
    echo "========================================"

    sleep 2
    exit 0
fi

echo "[RESEAU] Connexion Internet disponible."

# Génération dynamique de la configuration APT
echo "[APT] Préparation de la configuration..."

if ! CONFIG_APT=$(apt-config dump); then
    echo "[ERREUR] Lecture de la configuration APT."
    progression 100 "Erreur de maintenance. Extinction..."
    exit 1
fi

if ! {
    echo "#clear DPkg::Post-Invoke;"
    echo "#clear APT::Update::Post-Invoke-Success;"

    printf '%s\n' "$CONFIG_APT" | awk '
        /^(DPkg::Post-Invoke::|APT::Update::Post-Invoke-Success::)/ &&
        !/org.freedesktop.PackageKit/
    '
} > /etc/apt/securdev-shutdown.conf; then
    echo "[ERREUR] Génération de la configuration APT."
    progression 100 "Erreur de maintenance. Extinction..."
    exit 1
fi

echo "[APT] Configuration générée."

# Recherche des mises à jour APT
progression 10 "Recherche des mises à jour système..."

if apt-get -c /etc/apt/securdev-shutdown.conf \
    -o DPkg::Lock::Timeout=120 \
    -o APT::Update::Error-Mode=any update; then

    progression 30 "Installation des mises à jour système..."

    if [ ! -e /usr/sbin/policy-rc.d ] && [ ! -L /usr/sbin/policy-rc.d ]; then
        if (set -o noclobber; printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d); then
            trap 'rm -f /usr/sbin/policy-rc.d' EXIT
            chmod 755 /usr/sbin/policy-rc.d
            echo "[APT] Redémarrage des services temporairement désactivé."
        fi
    fi

    if apt-get -c /etc/apt/securdev-shutdown.conf \
        -o DPkg::Lock::Timeout=120 \
	-o Dpkg::Options::="--force-confdef" \
	-o Dpkg::Options::="--force-confold" \
	--with-new-pkgs -y upgrade; then

        echo "[SUCCÈS] Maintenance APT terminée."
    else
        echo "[ERREUR] Installation des mises à jour."
        RESULTAT=1
    fi
else
    echo "[ERREUR] Actualisation des dépôts."
    RESULTAT=1
fi

    if [ -n "$(trap -p EXIT)" ]; then
        rm -f /usr/sbin/policy-rc.d
        trap - EXIT
        echo "[APT] Politique temporaire supprimée."
    fi

# Maintenance Flatpak système
progression 60 "Maintenance des applications Flatpak..."

if command -v flatpak >/dev/null 2>&1; then
    echo "[FLATPAK] Vérification des applications..."

    if ! PAQUETS_SYSTEME=$(flatpak list --system --columns=ref); then
        echo "[ERREUR] Lecture des paquets Flatpak système."
        RESULTAT=1
    elif [ -n "$PAQUETS_SYSTEME" ]; then
        if flatpak update --system -y --noninteractive; then
            echo "[SUCCÈS] Maintenance Flatpak terminée."
        else
            echo "[ERREUR] Maintenance Flatpak."
            RESULTAT=1
        fi
    else
        echo "[FLATPAK] Aucun paquet installé."
    fi
fi

# Maintenance Flatpak des utilisateurs
progression 70 "Maintenance des applications personnelles..."

if command -v flatpak >/dev/null 2>&1; then

    while IFS=: read -r USERNAME UID_USER HOME_USER; do

        echo "[FLATPAK] Vérification : $USERNAME"

        if ! PAQUETS=$(runuser -u "$USERNAME" -- flatpak list --user --columns=ref </dev/null); then
            echo "[ERREUR] Lecture des paquets : $USERNAME"
            RESULTAT=1

        elif [ -n "$PAQUETS" ]; then
            if runuser -u "$USERNAME" -- flatpak update --user -y --noninteractive </dev/null; then
                echo "[SUCCÈS] Maintenance Flatpak : $USERNAME"
            else
                echo "[ERREUR] Maintenance Flatpak : $USERNAME"
                RESULTAT=1
            fi
        else
            echo "[FLATPAK] Aucun paquet personnel : $USERNAME"
        fi

    done < <(getent passwd | awk -F: '
        $3 >= 1000 && $3 < 60000 && $6 ~ /^\/home\// {
            print $1 ":" $3 ":" $6
        }
    ')
fi

# Maintenance Snap
progression 80 "Maintenance des applications Snap..."

if command -v snap >/dev/null 2>&1; then
    echo "[SNAP] Vérification des applications..."

    if systemctl is-active --quiet snapd.service; then
        if snap refresh; then
            echo "[SUCCÈS] Maintenance Snap terminée."
        else
            echo "[ERREUR] Maintenance Snap."
            RESULTAT=1
        fi
    else
        echo "[SNAP] Service inactif, maintenance ignorée."
    fi
fi

# Fin de la maintenance
if [ "$RESULTAT" -eq 0 ]; then
    progression 100 "Maintenance terminée. Extinction..."
else
    progression 100 "Maintenance incomplète. Extinction..."
fi

echo "Fin : $(date)"
echo "========================================"

if [ "$PLYMOUTH_ACTIF" -eq 1 ]; then
    sleep 2
fi

exit "$RESULTAT"
