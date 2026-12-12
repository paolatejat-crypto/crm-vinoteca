# Vinoteca Lumbre · CRM (fuente única de verdad de clientes)

> Proyecto individual "Build your own CRM". **Negocio y datos 100 % inventados**: ningún nombre, email ni teléfono pertenece a una persona real (los emails usan dominios reservados para ejemplos, `example.com/.net/.org`).

**Web en vivo:** `https://TU-PROYECTO.vercel.app` ← *(pon aquí tu URL de Vercel)*

## El negocio y el problema

Vinoteca Lumbre es una tienda de vinos de barrio en Madrid que vende en su local, en su tienda online y organiza catas cada mes. Cada canal guarda a sus clientes a su manera: la web por email, la caja por el email del ticket (cuando el cliente lo da) y las catas por el móvil apuntado en un formulario, sin email. La tienda cree tener **1.363 registros de clientes**, pero son **335 personas**. No sabe que quien vino a la cata del jueves es el mismo que compra Albariño online, ni a cuántos puede escribir legalmente. Sin una fuente única de verdad no puede premiar a sus mejores clientes, ni convertir a los asistentes a catas que nunca compraron, y gasta descuentos en gente que habría comprado igual.

## El modelo en un dibujo

```
source_online_orders ─┐
source_store_tickets ─┼──<  contact_source_link  >──  contact  ──<  interaction
source_tasting_signups┘   (qué fila es qué persona     │  ▲
                           y con qué regla)             │  └─ merged_into: el número "muerto" apunta al superviviente
                                                        └──<  identity_review (posibles coincidencias que decide un humano)
segment: guarda la REGLA (JSON) de cada audiencia, nunca la lista
```

- **`contact`**: una fila por persona. Su `contact_id` lo crea el CRM y no cambia nunca. El email y el móvil sirven para *encontrar* a alguien, no son su clave.
- **`interaction`**: todo lo que hizo cada persona (pedidos online, compras en tienda, catas), con fecha.
- **Fuentes en bruto + tabla de enlace**: las filas tal y como llegaron, sin limpiar, y un registro de qué fila se convirtió en qué persona y por qué regla. Así cualquier unión se puede explicar y deshacer.

Detalle completo: [docs/modelo-de-datos.md](docs/modelo-de-datos.md).

## La regla de identidad en cinco líneas

1. **Email igual** (sin espacios, minúsculas) → misma persona, se une sola.
2. **Sin email, mismo móvil** (formato +34XXXXXXXXX) → misma persona, se une sola.
3. **Mismo móvil, emails distintos** → se fusiona y se marca; sobrevive el número de cliente más antiguo.
4. **Mismo nombre + misma ciudad, nada más en común** → **no se une**; va a una cola de revisión humana.
5. **Nada coincide** → persona nueva con su propio número.

| Pasada | Regla | Filas de origen |
|---|---|---:|
| 1 | Email exacto | 577 |
| 2 | Móvil exacto | 142 |
| 3 | Mismo móvil, otro email (fusión marcada) | 18 |
| 4 | Nombre + ciudad → revisión | 5 |
| 5 | Persona nueva | 330 |
| 0 | Fila duplicada idéntica | 15 |
| — | Sin resolver (ticket anónimo, sin ningún dato) | 276 |
| | **Total** | **1.363** |

**Comprobado contra la verdad.** El generador de datos guarda quién es quién de verdad ([data/ground_truth.json](data/ground_truth.json)). De 313 personas reales identificables, el CRM crea 335 contactos. La diferencia se explica entera: +20 personas que compran en tienda dando su email y van a catas dando sólo el móvil (no hay ningún dato en común, así que no se pueden unir sin adivinar), +5 que están en la cola de revisión esperando a un humano y −3 parejas que comparten el email familiar y la pasada 1 une por error (el CRM las detecta y las enseña). Las 12 personas con dos emails y un mismo móvil se fusionan las 12, y los 15 duplicados exactos se detectan los 15.

## Los seis números de calidad (a 06/12/2026, último día con datos)

| Número | Valor | Sobre |
|---|---:|---|
| Contactos con email utilizable | 276 (82,4 %) | 335 contactos |
| Contactos con consentimiento (email o WhatsApp) | 183 (54,6 %) | 335 contactos |
| Filas de origen unidas a una persona existente | 737 (54,1 %) | 1.363 filas |
| Filas de origen sin resolver | 276 (20,2 %) | 1.363 filas |
| Contactos sin actividad en 24 meses | 41 (12,2 %) | 335 contactos |
| Contactos sin ningún canal disponible | 152 (45,4 %) | 335 contactos |

**Qué debería hacer la tienda:** 137 personas tienen un email válido pero no nos han dado permiso para escribirles; 63 de ellas sólo compran en la tienda física, donde nadie les pregunta. Pedir el permiso en caja (con algo a cambio, como prioridad en las catas) es la forma más barata de crecer la audiencia. Y el 20 % de las filas son ventas en tienda sin dueño: hace falta capturar la identidad en caja.

## Activación

Cuatro segmentos funcionando (con recuento en vivo y exportación a CSV) y un journey especificado con su grupo de control: [docs/plan-de-activacion.md](docs/plan-de-activacion.md).

## Qué construiría después

1. Botones "son la misma persona / no lo son" en la cola de revisión, que fusionen o descarten guardando quién lo decidió.
2. Deshacer una fusión desde la ficha (los datos ya lo permiten: `original_contact_id` en la tabla de enlace).
3. Tarjeta de socio en caja para que los tickets dejen de ser anónimos.
4. Historial de consentimiento completo (cada sí/no con fecha) en su propia tabla, en vez de quedarse sólo con el último.

## Cómo está hecho

Next.js (TypeScript, App Router) + Tailwind · Supabase (Postgres) · GitHub · Vercel.

- `supabase/schema.sql`: tablas, normalización, las 5 pasadas (`run_resolution()`), atributos derivados (`contact_profile`), segmentos y calidad.
- `data/*.csv`: las tres fuentes inventadas. `scripts/generate_data.py` las genera con defectos a propósito y guarda la verdad.
- `scripts/build_seed.py`: convierte los CSV en `supabase/seed.sql` y `supabase/setup_all.sql`.
- `scripts/check_resolution.py`: compara la resolución con la verdad.
- `app/`: las pantallas (contactos, ficha, segmentos, calidad, modelo).

Para ponerlo en marcha: [docs/PUBLICAR.md](docs/PUBLICAR.md).

## Uso de IA

Construido con Claude (Anthropic) como asistente de programación: código, SQL, generación de datos y borradores de la documentación. Lo que salió mal y cómo se corrigió está en [docs/log-ia.md](docs/log-ia.md).
