docker compose down

docker compose up -d --build

- Fix of windows CRLF: (Get-Content entrypoint.sh -Raw) -replace "`r`n", "`n" | Set-Content -NoNewline entrypoint.sh
- get passwd: docker compose exec koha koha-passwd {{library_name}}
