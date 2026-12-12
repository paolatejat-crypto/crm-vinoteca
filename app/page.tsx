import Link from "next/link";
import { Card, Stat } from "@/components/ui";
import { METHOD_LABEL, num, pct } from "@/lib/format";
import { getPassCounts, getQuality } from "@/lib/queries";

export const dynamic = "force-dynamic";

export default async function Home() {
  const [q, passes] = await Promise.all([getQuality(), getPassCounts()]);
  const rowsInFiles = q.source_rows_total;

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold">Vinoteca Lumbre: un solo cliente, no tres</h1>
        <p className="mt-3 max-w-3xl leading-relaxed text-stone-700">
          Vinoteca Lumbre es una tienda de vinos de barrio en Madrid que vende en su local, en su tienda online y
          organiza catas cada mes. Cada canal guarda a sus clientes a su manera: la web por email, la caja por el
          email del ticket (cuando lo dan) y las catas por el móvil apuntado en un formulario. Hoy la tienda cree
          tener <strong>{num(rowsInFiles)}</strong> registros de clientes, pero no sabe que quien vino a la cata del
          jueves es el mismo que compra Albariño online, ni a cuántos de ellos puede escribir legalmente. Sin una
          fuente única de verdad no puede invitar a sus mejores clientes antes que a nadie, no puede convertir a los
          asistentes a catas que nunca compraron y gasta descuentos en gente que habría comprado igual.
        </p>
      </div>

      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <Stat label="Filas en las 3 fuentes" value={num(rowsInFiles)} sub="lo que la tienda creía tener" />
        <Stat label="Personas reales (contactos)" value={num(q.contacts_total)} sub="después de unir duplicados" />
        <Stat label="Se les puede escribir" value={num(q.with_consent)} sub={`${pct(q.with_consent, q.contacts_total)} del total`} />
        <Stat label="Filas sin dueño" value={num(q.unresolved_rows)} sub="tickets anónimos y filas ilegibles" />
      </div>

      <Card title="Cómo decide el CRM que dos filas son la misma persona">
        <ol className="list-decimal space-y-1 pl-5 text-stone-700">
          <li><strong>Email igual</strong> (normalizado): misma persona. Se une sola.</li>
          <li><strong>Sin email, mismo móvil</strong> (normalizado): misma persona. Se une sola.</li>
          <li><strong>Mismo móvil con emails distintos</strong>: se une y queda marcada para revisar.</li>
          <li><strong>Mismo nombre y ciudad</strong>, sin email ni móvil en común: <em>no se une</em>; va a una cola de revisión humana.</li>
          <li><strong>Nada coincide</strong>: es una persona nueva y recibe su propio número de cliente.</li>
        </ol>
        <table className="mt-4 max-w-xl text-sm">
          <thead><tr><th>Regla</th><th className="num">Filas</th><th className="num">% del total</th></tr></thead>
          <tbody>
            {passes.map((p) => (
              <tr key={p.match_method}>
                <td>{METHOD_LABEL[p.match_method] ?? p.match_method}</td>
                <td className="num">{num(p.source_rows)}</td>
                <td className="num">{pct(p.source_rows, rowsInFiles)}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="mt-3 text-sm"><Link className="link" href="/model">Ver el modelo de datos y la regla completa →</Link></p>
      </Card>

      <div className="grid gap-4 md:grid-cols-3">
        <Card title="Contactos"><p className="text-sm text-stone-600">Busca a cualquier persona y mira sus compras, catas y de qué filas sale.</p><Link className="link text-sm" href="/contacts">Abrir →</Link></Card>
        <Card title="Segmentos"><p className="text-sm text-stone-600">Audiencias definidas como reglas, con recuento en vivo y exportación.</p><Link className="link text-sm" href="/segments">Abrir →</Link></Card>
        <Card title="Calidad de datos"><p className="text-sm text-stone-600">Los seis números que dicen cuánto vale esta base de datos.</p><Link className="link text-sm" href="/quality">Abrir →</Link></Card>
      </div>
    </div>
  );
}
