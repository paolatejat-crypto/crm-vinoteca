# Cómo publicarlo (paso a paso, sin saber programar)

Tiempo: unos 30 minutos. Todo es gratis y no pide tarjeta.

## 1. Crea tres cuentas
1. **GitHub**: entra en github.com y regístrate.
2. **Supabase**: entra en supabase.com → *Start your project* → *Continue with GitHub*.
3. **Vercel**: entra en vercel.com → *Sign up* → *Continue with GitHub*.

## 2. La base de datos (Supabase)
1. En Supabase pulsa **New project**. Ponle un nombre (`crm-vinoteca`), inventa una contraseña de base de datos (guárdala) y elige la región **Europe (Frankfurt o Paris)**. Pulsa *Create* y espera un par de minutos.
2. En el menú de la izquierda abre **SQL Editor** → **New query**.
3. Abre el archivo `supabase/setup_all.sql` de este proyecto, copia **todo** su contenido, pégalo y pulsa **Run**. Al acabar verás una tabla pequeña con los recuentos (email_exact 577, new_contact 330…). Eso significa que las tablas, los datos y la unión de duplicados ya están hechos.
4. Abre **Table Editor**: verás las tablas con datos (contact, interaction…).
5. Copia dos datos, los necesitas en el paso 4:
   - **Project URL**: en *Project Settings → Data API* (o el botón **Connect** arriba). Es algo como `https://abcdxyz.supabase.co`.
   - **Secret key**: en *Project Settings → API Keys*, la clave **secret** (empieza por `sb_secret_…`). Si sólo ves la pestaña *Legacy*, usa la **service_role**. **Esta clave nunca se pega en GitHub ni se enseña en el vídeo.**

## 3. El código (GitHub)
El proyecto ya tiene su historial de commits. Tienes dos opciones:
- **Fácil:** conecta GitHub a Claude y pídele que suba el repositorio por ti. Luego, en GitHub, *Settings → General → Danger Zone → Change visibility → Public* (el brief exige que sea público).
- **Tú misma:** instala GitHub Desktop, *File → Add local repository* → elige la carpeta `crm-vinoteca` → *Publish repository* y **desmarca** "Keep this code private".

## 4. La web (Vercel)
1. En Vercel: **Add New… → Project** → elige el repositorio `crm-vinoteca` → **Import**.
2. Antes de pulsar Deploy, abre **Environment Variables** y añade dos:
   - `SUPABASE_URL` = la Project URL del paso 2
   - `SUPABASE_SECRET_KEY` = la secret key del paso 2
3. Pulsa **Deploy** y espera un minuto. Te dará una dirección tipo `crm-vinoteca.vercel.app`.
4. Si añades o cambias una variable después, ve a *Deployments → ⋯ → Redeploy*: Vercel no la usa hasta que vuelves a desplegar.

## 5. Comprueba antes de entregar
- Abre la URL en el móvil, en una ventana privada.
- Pasa por las 5 pantallas: Inicio, Contactos, una ficha, Segmentos (cambia un filtro y mira cómo cambia el número, guarda un segmento, descarga el CSV) y Calidad de datos.
- Pon tu URL en la primera línea del `README.md`.

## Si algo falla
| Ves | Casi siempre es |
|---|---|
| Página de error en Vercel | Faltan las variables del paso 4, o no has hecho Redeploy después de añadirlas |
| "permission denied" | Has puesto la clave *publishable/anon* en vez de la *secret* |
| Las tablas están vacías | El `setup_all.sql` no se ejecutó entero: vuelve a pegarlo todo y pulsa Run (se puede repetir sin problema) |
