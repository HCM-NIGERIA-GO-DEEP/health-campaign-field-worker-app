# Reads a zip file, and an APK is one. Load this file with "source", in a script with pipefail.
# It takes unzip, or else the tar.exe of Windows: Git for Windows 2.56.1 has no unzip.
WINDOWS_TAR="${SYSTEMROOT:-}/System32/tar.exe"

can_read_zip() { command -v unzip >/dev/null || [[ -x "$WINDOWS_TAR" ]]; }

zip_names() { # zip file. Prints the names in it, one in each line. Not 0 if a part of the file is missing
  local size start
  if command -v unzip >/dev/null; then unzip -Z1 "$1"; return; fi
  # tar.exe does not see each missing part. The last 22 bytes say how long the list of names in front of them
  # is, and where it starts. This also refuses a zip file that ends with a comment, but our APKs have none.
  read -r size start < <(tail -c 22 "$1" | od -An -tu4 -j 12 -N 8)
  ((start + size + 22 == $(wc -c <"$1"))) && "$WINDOWS_TAR" -tf "$1" | tr -d '\r'
}

# If an entry is locked, both programs ask for a password in the terminal, and wait. So they get one.
zip_file() { # zip file, name. Prints the content. Not 0 if the name is not there
  if command -v unzip >/dev/null; then unzip -P x -p "$1" "$2"; else "$WINDOWS_TAR" --passphrase x -xOf "$1" "$2"; fi
}
