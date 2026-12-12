# Log de IA

**Herramienta:** Claude (Anthropic), como asistente de programación, para todo el proyecto: generador de datos, SQL, pantallas en Next.js y borradores de la documentación.

## Lo que pedí y salió bien a la primera

Le pedí el CRM completo para una vinoteca con tres fuentes (web, caja y catas), siguiendo la forma del club de pádel del brief. Las pasadas 1 a 3 de la resolución de identidad coincidieron a la primera con la verdad del generador: las 12 personas con dos emails y un mismo móvil se fusionaron las 12, y los 15 duplicados exactos se detectaron los 15. Las pantallas de contactos, ficha y segmentos compilaron y funcionaron a la primera.

## Lo que hizo mal con total seguridad, y cómo se detectó

**La cola de revisión (pasada 4) se quedaba corta.** La primera versión comparaba cada fila "sólo nombre + ciudad" con las personas que *ya existían* cuando se ejecutaba la pasada 4. Pero una persona que sólo va a catas aparece dos veces en el mismo fichero: una con móvil y otra sin él. La de móvil todavía no era un contacto (se crea en la pasada 5), así que la fila sin móvil acababa como persona nueva sin que nadie la revisara. El código parecía correcto y daba números razonables (3 en revisión). Se detectó al comparar la resolución con la verdad del generador (`scripts/check_resolution.py`): la persona real nº 72 aparecía repartida en **tres** contactos y ninguno estaba en la cola de revisión. Se corrigió añadiendo una segunda comprobación de la pasada 4 después de la 5. Ahora hay 5 en revisión y las 5 son, de verdad, la misma persona.

**Otros fallos que se cazaron antes de publicar:**
- Para quitar tildes usaba la extensión `unaccent` como `public.unaccent`. En Supabase las extensiones se instalan en otro esquema (`extensions`), así que habría fallado justo en el despliegue. Se cambió por una función propia sin dependencias.
- Activó la seguridad por filas (RLS) en todas las tablas y dio la protección por hecha. Pero las *vistas* de Postgres no respetan RLS, y Supabase da permiso de lectura a la clave pública por defecto: cualquiera con esa clave habría podido leer `contact_profile` entera. Se añadió un `revoke` explícito y se comprobó que la clave pública recibe "permission denied".
- El esqueleto de Next.js 16 trae activada por defecto una caché nueva ("Cache Components") que cambia cómo se escriben las páginas que leen datos. Para un CRM, donde cada visita tiene que ver los datos de ese momento, se desactivó y cada página se marca como dinámica.

## Lo que se decidió o corrigió a mano

- Que el nombre **nunca** une solo (pasada 4 = revisión, no fusión).
- Que dar el email en caja para el ticket **no** es permiso de marketing.
- Que un teléfono escrito en el campo nombre se queda en NULL en vez de "rescatarlo".
- Que la fecha de referencia sea el último día con datos y no "hoy", para que los números del README no cambien solos cada día.
- Detectar los emails familiares compartidos (3 parejas unidas por error en la pasada 1) y enseñarlos en vez de esconderlos.

## Una cosa que ahora entiendo y antes no

Lo que más me ha sorprendido es que la tienda creía tener 1.363 clientes y en realidad son solo 335 personas, que solo puede escribir legalmente a 183 de ellas, y que hay 276 registros (casi todos compras en tienda) de los que no sabe quién los hizo. Ahora entiendo que sin juntar los datos un negocio no conoce de verdad a sus clientes.
