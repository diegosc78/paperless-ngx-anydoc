# paperless-ngx-anydoc

[paperless-ngx](https://github.com/paperless-ngx/paperless-ngx) con un parser nativo
(anydoc + pdf-inspector, Rust) en lugar de Tika para documentos de oficina y PDFs con texto.

Este repo **no contiene paperless-ngx**: solo el delta (`overlay/`) y un `Makefile` que descarga una
release oficial, le aplica el delta, lo verifica y construye la imagen.

```bash
make status     # ¿hay release nueva de upstream?
make upgrade    # descargar + aplicar + verificar + guardar
make image smoke
```

Todo lo demás (cómo actualizar, qué hacer si falla un parche, despliegue, decisiones): **[FORK.md](FORK.md)**.
