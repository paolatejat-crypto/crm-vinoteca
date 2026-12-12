import { Card, PageTitle } from "@/components/ui";

export const dynamic = "force-static";

const TABLES: [string, string, string][] = [
  ["contact", "Una persona real, cliente o prospect", "contact_id (lo crea el CRM), email_norm, phone_norm, display_name, name_norm, city, consent_email(+fecha, origen), consent_whatsapp(+fecha, origen), merged_into"],
  ["interaction", "Algo que hizo una persona, con fecha", "interaction_id, contact_id, occurred_at, type, is_purchase, amount_eur, channel, detail, wine_style, source_name, source_row_id"],
  ["source_online_orders", "Un pedido de la web, tal cual llegó", "raw_id, order_id, customer_name, email, phone, ordered_at, product, wine_style, amount_eur, shipping_city, newsletter_optin"],
  ["source_store_tickets", "Un ticket de caja, tal cual llegó", "raw_id, ticket_id, sold_at, customer_email (a veces), product, wine_style, amount_eur"],
  ["source_tasting_signups", "Una inscripción a una cata, tal cual llegó", "raw_id, signup_id, full_name, mobile, city, tasting, signed_up_on, whatsapp_ok  (sin email)"],
  ["contact_source_link", "Qué fila de qué fuente es qué persona, y por qué", "link_id, contact_id, source_name, source_row_id, match_method, match_pass, match_score, flagged, original_contact_id"],
  ["identity_review", "Una posible coincidencia que decide un humano", "review_id, source_row, new_contact_id, candidate_contact_id, reason, status"],
  ["segment", "Una audiencia guardada como regla", "segment_id, name, description, definition (JSON)"],
];

export default function Model() {
  return (
    <div className="space-y-6">
      <PageTitle title="Modelo de datos y regla de identidad">
        Lo que la vinoteca necesita recordar, qué es cada cosa y cómo se conectan.
      </PageTitle>

      <Card title="Las tablas">
        <div className="overflow-x-auto">
          <table className="text-sm">
            <thead><tr><th>Tabla</th><th>Una fila es…</th><th>Campos importantes</th></tr></thead>
            <tbody>{TABLES.map(([t, r, f]) => <tr key={t}><td className="font-mono text-xs">{t}</td><td>{r}</td><td className="text-xs text-stone-600">{f}</td></tr>)}</tbody>
          </table>
        </div>
      </Card>

      <Card title="Cómo se conectan">
        <pre className="overflow-x-auto rounded bg-stone-100 p-3 text-xs leading-relaxed">{`source_online_orders ─┐
source_store_tickets ─┼──<  contact_source_link  >──  contact  ──<  interaction
source_tasting_signups┘      (una fila de origen        │  ▲
                              → como mucho 1 persona)    │  └── merged_into (un número muerto apunta al superviviente)
                                                         └──<  identity_review (posibles coincidencias, sin unir)
segment: guarda una regla (JSON) que se ejecuta contra contact + interaction`}</pre>
        <ul className="mt-3 list-disc space-y-1 pl-5 text-sm text-stone-700">
          <li>Una persona tiene muchas interacciones. Cada interacción es de exactamente una persona.</li>
          <li>Una persona tiene muchos enlaces a filas de origen. Cada fila de origen se resuelve como mucho en una persona.</li>
          <li>Las fuentes nunca apuntan directamente a una persona: sólo a través de la tabla de enlace, porque unir es una decisión y las decisiones se apuntan.</li>
          <li>El email, el móvil o el nombre sirven para <em>encontrar</em> a alguien; el número de cliente es como le <em>llamamos</em>. Ninguno de ellos es la clave.</li>
        </ul>
      </Card>

      <Card title="La regla de identidad (en orden, de la señal más fuerte a la más débil)">
        <table className="text-sm">
          <thead><tr><th>Pasada</th><th>Regla</th><th>Confianza</th><th>Qué hace</th></tr></thead>
          <tbody>
            <tr><td>0</td><td>Fila idéntica a otra de la misma fuente</td><td>—</td><td>Se enlaza a la misma persona pero no cuenta dos veces</td></tr>
            <tr><td>1</td><td>Email normalizado igual (sin espacios, en minúsculas)</td><td>Alta</td><td>Se une automáticamente</td></tr>
            <tr><td>2</td><td>Sin email, móvil normalizado igual (+34XXXXXXXXX)</td><td>Alta</td><td>Se une automáticamente</td></tr>
            <tr><td>3</td><td>Mismo móvil, emails distintos</td><td>Media</td><td>Se fusiona y se marca ⚑; sobrevive el número más antiguo</td></tr>
            <tr><td>4</td><td>Mismo nombre normalizado + misma ciudad, nada más en común</td><td>Baja</td><td><strong>No se une.</strong> Persona nueva + cola de revisión</td></tr>
            <tr><td>5</td><td>Nada coincide</td><td>—</td><td>Persona nueva con su propio número</td></tr>
          </tbody>
        </table>
        <ul className="mt-3 list-disc space-y-1 pl-5 text-sm text-stone-700">
          <li>Una fila resuelta en una pasada no se vuelve a mirar en las siguientes.</li>
          <li>Cada decisión escribe una fila en <code>contact_source_link</code> con la regla y la confianza: sin fila de enlace, no hay unión.</li>
          <li>No se quitan los puntos ni los “+etiquetas” de Gmail: sería adivinar.</li>
          <li>Un valor que no se puede leer (email sin dominio, móvil incompleto, un teléfono escrito en el campo nombre) se queda vacío; nunca se corrige a ojo.</li>
          <li>¿Por qué el nombre no basta? En una ciudad hay más de una “María García”. Unir por nombre destruye datos de dos personas distintas; por eso lo decide un humano.</li>
          <li>Límite conocido: dos personas que comparten el email familiar se unen en la pasada 1. El CRM las detecta (mismo email, nombres distintos) y las enseña en Calidad de datos.</li>
        </ul>
      </Card>
    </div>
  );
}
