# Instrucciones para agentes (LLM)

Lee **FORK.md → "Paso a paso"** antes de actuar. Este repo NO es paperless-ngx: es un delta pequeño
(`overlay/`) que `make` aplica sobre una release oficial descargada en `build/` (desechable).

## Reglas

1. Actualizar a una release nueva = `make status`, `make upgrade`, resolver lo que reporte, `make image smoke`.
   No hagas nada más a mano; no explores el árbol de upstream entero (usa `make report`).
2. La fuente de verdad es `overlay/`, `deploy/`, `scripts/` y `FORK.md`. `build/` se borra con cada `make apply`.
   Si arreglas algo dentro de `build/` (p. ej. un conflicto de parche) termina SIEMPRE con `make verify` y `make save`;
   `make apply` se niega a borrar ediciones sin guardar (no uses `FORCE=1` sin que lo pida el usuario).
3. `pyproject.toml` y `uv.lock` se generan: las dependencias propias se editan en `overlay/deps.txt`.
4. Mantén mínima la huella sobre ficheros de upstream: código nuevo → `overlay/files/`, no un parche.
   Nunca parchees el `Dockerfile` sin discutirlo (ver FORK.md, "Dockerfile").
5. Antes de commitear: `make lint` debe pasar. Nunca subas secretos (`deploy/docker-compose.env` está ignorado).
6. No hagas `git push`, `docker push` ni crees releases/tags salvo petición explícita del usuario.
7. Si un test de `src/paperless/tests/parsers/anydoc/` falla tras un upgrade, el fallo es información:
   mira `make report` (qué cambió en upstream) antes de tocar tests o código.
