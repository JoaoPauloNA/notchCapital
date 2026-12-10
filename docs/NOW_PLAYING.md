# Fonte de dados do Now Playing

**Escolha:** AppleScript de cada app (Spotify e Apple Music), via `NSAppleScript`.

**Por quê:** o MediaRemote (Now Playing do sistema) é privado e, desde o macOS 15.4, o
`mediaremoted` exige um entitlement da Apple; apps comuns ficam sem acesso. Não há API
pública para ler o que *outros* apps tocam. O AppleScript dos dois apps é público e estável,
dá título, artista, álbum e capa, e aceita comandos (play/pause, próxima, anterior, aleatório).

**Custos:** pede permissão de Automação na primeira vez (`NSAppleEventsUsageDescription`);
cada app novo precisa de código próprio. Erros aparecem na barra, sem fallback silencioso.

**Limites:** Spotify não tem "curtir" por script (botão desligado); "fila" só abre o app.
Pesquisa feita em 09/12/2026 (resultados da web + conhecimento prévio).
