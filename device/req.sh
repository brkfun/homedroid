(cat "$1"; sleep 6) | timeout 30 nc "$2" "$3"
