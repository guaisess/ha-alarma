# App Alarma Casa — agent guide

## Stack
- Solo Android (sin iOS)
- UI con `package:material_ui` (el import `flutter/material.dart` está obsoleto en Flutter 3.50)
- `pubspec.lock` SE versiona (compilaciones reproducibles)

## Version bump workflow (every change)
1. `pubspec.yaml`: formato `AAAA.MM.V+B` (ej. `2026.11.1+41`): `V` +1 en cada cambio y vuelve a 1 al empezar el mes; `B` (build number) +1 siempre
   - Versionar también los ficheros modificados (cabecera `// Versión AAAA.MM.V`)
2. Sin `version.json`: las actualizaciones las gestiona Google Play (el workflow sube el AAB)
3. `README.md`: add changelog entry at top of version history section

## Dependencies worth knowing
- `flutter_secure_storage` — token & code (not plaintext SharedPreferences)

## Android specifics
- CI-only build: GitHub Actions workflow in `.github/workflows/build.yml` (Flutter 3.50.1, Java 21); compila un AAB para Google Play (paquete `es.fernandezbadia.alarmacasa`)

## UI conventions
- All UI in Spanish (`es_ES` locale)
- Emojis used in section titles (🎨 🌐 🔑 ⚙️ 🔄 💾)
- Todos los comentarios en español

## Testing
- Tests en `test/` (`flutter test`, también en el CI antes de compilar): modelos, historial, parseo de HA, controlador (zonas/robots/widget) y copia de seguridad.
- El controlador expone ganchos `@visibleForTesting` (`setConfigForTest`, `onWsEntityForTest`...) para probarlo sin red.
- El Kotlin, el widget y el flujo de Gradle solo se verifican en el CI.
