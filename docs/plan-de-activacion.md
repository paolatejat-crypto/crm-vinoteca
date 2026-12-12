# Plan de activación · Vinoteca Lumbre

Un CRM que nadie activa es un archivador. Estos segmentos están **funcionando en la web** (pantalla Segmentos), con recuento en vivo y exportación a CSV. Los números son a 06/12/2026, el último día con datos; al reabrir un segmento se recalcula.

En **todos** se aplica una regla fija que no se puede desactivar: sólo entra quien tiene un dato válido en el canal **y** ha dado permiso en ese canal.

## Segmento 1 · Segunda compra (onboarding) · 10 personas

| | |
|---|---|
| Condición en los datos | 1 sola compra, hecha hace entre 30 y 90 días; email con permiso |
| Regla guardada | `{"channel":"email","max_purchases":1,"min_days_since_first":30,"max_days_since_first":90}` |
| Qué hacemos | Email con una recomendación de su mismo estilo (el CRM sabe su estilo preferido) y una invitación a la próxima cata |
| Por qué | La segunda compra es donde empieza la relación. Sin descuento: es una recomendación, no una rebaja |

## Segmento 2 · Reactivación de inactivos con permiso · 70 personas

| | |
|---|---|
| Condición en los datos | Más de 9 meses sin comprar (etapa *lapsed*); email con permiso |
| Regla guardada | `{"channel":"email","lifecycle":["lapsed"]}` |
| Qué hacemos | Dos emails separados 2 semanas ("Te echamos de menos" + novedades de su estilo) |
| Parada | Se acaba al comprar o tras el segundo email |
| Supresión | Quien no abra ninguno de los dos sale de las campañas de email 6 meses: seguir escribiendo a quien no lee daña la entrega a todos los demás |

## Segmento 3 · Asistentes a catas que nunca compraron · 32 personas

| | |
|---|---|
| Condición en los datos | Etapa *prospect* (0 compras); WhatsApp con permiso |
| Regla guardada | `{"channel":"whatsapp","lifecycle":["prospect"]}` |
| Qué hacemos | Mensaje de conversión. Es **la única audiencia donde un descuento está justificado**: todavía no son clientes |

## Segmento 4 · Top 10 %: acceso anticipado · 17 personas

| | |
|---|---|
| Condición en los datos | Decil 10 por gasto total; email con permiso |
| Regla guardada | `{"channel":"email","top_value_decile":true}` |
| Qué hacemos | Sin descuento. Reserva anticipada en las catas y en las añadas limitadas: no cuesta nada y protege el margen |

## Journey (disparador) · "Después de la cata"

| | |
|---|---|
| **Evento que lo dispara** | Una inscripción a cata (`interaction.type = 'tasting_signup'`) de alguien que nunca ha comprado. El journey empieza 3 días después de la cata |
| **Quién entra** | Prospects (0 compras) con móvil válido y permiso de WhatsApp: hoy serían las 32 personas del segmento 3 cuando les toque |
| **Quién queda excluido** | Quien compre entre la cata y el día 3 (ya convirtió); quien no tenga permiso de WhatsApp (regla fija); quien ya haya entrado en este journey en los últimos 90 días; los contactos pendientes en la cola de revisión de identidad (podríamos estar escribiendo a un duplicado) |
| **Mensajes** | Día 3: WhatsApp con los vinos que se probaron en la cata y un 10 % de descuento válido 14 días. Día 10: recordatorio sólo si no ha comprado. Fin |
| **Grupo de control** | El 20 % de quienes cumplan la condición, elegido de forma fija por número de cliente (`contact_id % 5 = 0`), **no recibe nada**. Fijo para que la misma persona no salte de grupo |
| **Cómo sabremos si funciona** | % que hace su primera compra (online o en tienda con email) en los 30 días siguientes a la cata: grupo que recibe los mensajes contra grupo de control. Si la diferencia no paga el 10 % de descuento, se quita el descuento y se prueba sólo la recomendación |

No se envía nada: el CRM produce la audiencia y define cómo medirla.

## Por qué la exportación lleva tan pocos campos

El CSV de cada segmento sólo lleva `contact_id`, nombre de pila, el dato del canal (email **o** móvil, no los dos) y el estilo preferido. Es lo que necesita una campaña. No salen importes, historial, ciudad ni el otro canal: lo que no se exporta no se puede filtrar ni usar para otra cosa sin permiso.
