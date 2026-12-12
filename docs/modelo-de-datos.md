# Modelo de datos · Vinoteca Lumbre

## Qué es un cliente aquí

Una **persona** que compra vino (en tienda o en la web) o que ha venido a una cata. Clientes y prospects viven en la misma tabla; los distingue su etapa (`lifecycle_stage`), no estar en tablas distintas. No modelamos hogares ni empresas: la vinoteca vende a particulares.

## Entidades

| Tabla | Una fila es | Clave | Campos importantes |
|---|---|---|---|
| `contact` | una persona, cliente o prospect | `contact_id` (lo genera el CRM) | email_norm, phone_norm, display_name, name_norm, city, consent_email (+fecha, origen), consent_whatsapp (+fecha, origen), merged_into |
| `interaction` | algo que hizo una persona, con fecha | `interaction_id` | contact_id, occurred_at, type, is_purchase, amount_eur, channel, detail, wine_style, source_name, source_row_id |
| `source_online_orders` | un pedido web, tal cual llegó | `raw_id` | order_id, customer_name, email, phone, ordered_at (aaaa-mm-dd), product, wine_style, amount_eur, shipping_city, newsletter_optin |
| `source_store_tickets` | un ticket de caja, tal cual llegó | `raw_id` | ticket_id, sold_at (dd/mm/aaaa), customer_email (sólo si pidió ticket por email), product, wine_style, amount_eur |
| `source_tasting_signups` | una inscripción a una cata, tal cual llegó | `raw_id` | signup_id, full_name, mobile, city, tasting, signed_up_on (dd/mm/aaaa), whatsapp_ok — **sin email** |
| `contact_source_link` | una fila de origen resuelta (o no) en una persona | `link_id`; único (source_name, source_row_id) | contact_id, match_method, match_pass, match_score, flagged, original_contact_id |
| `identity_review` | una posible coincidencia débil que decide un humano | `review_id` | new_contact_id, candidate_contact_id, reason, status |
| `segment` | una audiencia guardada como regla | `segment_id` | name, description, definition (JSON) |

Cada fuente trae su propio identificador (`order_id`, `ticket_id`, `signup_id`) y su propia idea de quién es alguien: la web por email, la caja por email *a veces*, las catas por móvil. Guardamos además `raw_id` porque una fuente puede repetir su propio id (filas duplicadas).

**Capa de negocio** (lo que necesita una vinoteca y no un club de pádel): `wine_style` en cada compra para calcular el **estilo preferido**, el nombre de la **cata** a la que vino, y el consentimiento de **WhatsApp**, que es el canal con el que la tienda avisa de las catas.

## Relaciones y cardinalidad

- Una persona tiene **muchas** interacciones; cada interacción pertenece a **exactamente una** persona.
- Una persona tiene **muchos** enlaces de origen; cada fila de origen se resuelve en **como mucho una** persona (o en ninguna: `unresolved`).
- Las tablas de origen **nunca** apuntan a una persona directamente: sólo a través de `contact_source_link`, porque unir es una decisión y las decisiones se registran.
- Una persona fusionada no se borra: `merged_into` apunta al superviviente. Cualquier cosa que use el número viejo sigue funcionando (en la web, `/contacts/<número viejo>` lleva al superviviente). Todas las listas filtran `merged_into is null`.
- Un segmento no apunta a personas: guarda una regla que se ejecuta cada vez.

## Normalización (de camino al registro único; la fuente no se toca)

| Campo | Qué se hace | Si no se puede leer |
|---|---|---|
| Email | quitar espacios, minúsculas. **No** se quitan puntos ni "+etiquetas" de Gmail (sería suponer) | NULL (p.ej. `maria.lopez@`) |
| Móvil | quitar todo lo que no sea dígito, aceptar 34 / 0034 delante, exigir 9 dígitos que empiecen por 6 o 7 → `+34XXXXXXXXX` | NULL |
| Nombre | minúsculas, sin tildes, espacios colapsados; sólo para comparar (se muestra el original) | NULL si lleva dígitos (un teléfono escrito en el nombre) |
| Fecha | acepta `dd/mm/aaaa` o `aaaa-mm-dd` y comprueba que la fecha existe | NULL |

Valores que quedaron en NULL tras normalizar (son hallazgos, no errores):

| Fuente | Filas | Email NULL | …de ellos, escrito pero ilegible | Móvil NULL | Nombre NULL | Fecha NULL |
|---|---:|---:|---:|---:|---:|---:|
| Pedidos online | 627 | 15 | 4 | 0 | 0 | 0 |
| Tickets de tienda | 541 | 271 | 0 | — | — | 0 |
| Catas | 195 | — | — | 14 | 8 | 0 |

Los 271 tickets sin email son compras anónimas: el 50 % de la caja no se puede atribuir a nadie. Los 8 nombres NULL son teléfonos escritos en el campo nombre: no los "rescatamos" moviéndolos al campo móvil, porque eso sería adivinar.

## La regla de identidad

Se ejecuta en pasadas, de la señal más fuerte a la más débil. Una fila resuelta en una pasada no se vuelve a mirar. Cada decisión escribe su fila en `contact_source_link` con la regla y la confianza. Es idempotente: sólo procesa filas sin enlace, así que ejecutarla otra vez no crea duplicados.

| Pasada | Regla | Confianza | Acción | Filas |
|---|---|---|---|---:|
| 0 | Fila idéntica a otra anterior de la misma fuente | — | misma persona, no crea interacción | 15 |
| 1 | Email normalizado igual | alta (1.0) | une automáticamente | 577 |
| 2 | Sin email, móvil normalizado igual | alta (1.0) | une automáticamente | 142 |
| 3 | Mismo móvil, emails distintos | media (0.8) | fusiona, marca ⚑, sobrevive el número más antiguo | 18 |
| 4 | Mismo nombre normalizado + misma ciudad, nada más en común | baja (0.5) | **no une**: persona nueva + cola de revisión | 5 |
| 5 | Nada coincide | — | persona nueva | 330 |
| — | Sin ningún identificador | — | sin resolver | 276 |

"De 1.363 filas de origen, 577 se resolvieron por email, 142 por móvil, 18 se fusionaron y marcaron por compartir móvil, 5 están en revisión, 330 son personas nuevas, 15 eran duplicados exactos y 276 no se pueden atribuir a nadie."

**Lo que la regla se niega a hacer:** unir por nombre. En una ciudad hay más de una "María García"; una fusión automática por nombre mezcla las compras y los permisos de dos personas distintas, y eso es muy difícil de deshacer. Por eso la pasada 4 sólo propone.

**Su límite conocido:** dos personas que usan el mismo email familiar se unen en la pasada 1 (pasa 3 veces en los datos). El CRM lo detecta (mismo email con nombres de pila distintos) y lo enseña en Calidad de datos.

## Atributos derivados (vista `contact_profile`, nunca escritos a mano)

Compras, valor total, primera y última compra, recencia en días, compras en 12 meses, catas, estilo preferido (el más comprado), decil de valor y etapa:

| Etapa | Regla |
|---|---|
| prospect | 0 compras (ha venido a una cata) |
| customer | 1 compra, la última hace ≤ 270 días |
| repeat | 2+ compras, la última hace ≤ 270 días |
| lapsed | última compra hace > 270 días |

La fecha de referencia es el último día con actividad en los datos (06/12/2026), para que los números sean reproducibles.

## Consentimiento y alcanzabilidad

- Email: manda la última respuesta a la casilla de newsletter de la web (con fecha y pedido de origen). Dar el email en caja para el ticket **no** es permiso de marketing.
- WhatsApp: manda la última respuesta en el formulario de catas.
- Alcanzable por un canal = dato válido **y** permiso en ese canal. Esta regla va fija al final de toda consulta de segmento: no hay ninguna casilla en la interfaz que pueda saltársela.
