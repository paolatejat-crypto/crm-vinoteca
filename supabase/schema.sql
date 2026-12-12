-- =====================================================================================
--  CRM Vinoteca Lumbre · esquema completo
--  Ejecutar entero en Supabase → SQL Editor (se puede ejecutar varias veces: borra y
--  vuelve a crear todo). Después: seed.sql (datos) y  select * from run_resolution();
--
--  Tres tipos de tabla:
--   1. La persona ............ contact
--   2. Lo que pasa ........... interaction
--   3. Las fuentes en bruto .. source_online_orders, source_store_tickets,
--                              source_tasting_signups  + contact_source_link (quién es quién y por qué)
--  Más: identity_review (cola de revisión) y segment (segmentos guardados como reglas).
-- =====================================================================================

drop view if exists v_resolution_counts, v_suspect_shared_email, contact_profile, v_contact_phone, v_source_rows cascade;
drop function if exists segment_members(jsonb), segment_count(jsonb), data_quality(), run_resolution(), reset_resolution(),
  crm_as_of(), refresh_contact_attributes(), norm_email(text), norm_phone(text), norm_name(text), parse_date(text), parse_amount(text) cascade;
drop table if exists segment, identity_review, interaction, contact_source_link, contact,
  source_online_orders, source_store_tickets, source_tasting_signups cascade;

-- -------------------------------------------------------------------------------------
-- 3. FUENTES EN BRUTO: tal y como llegaron. Todo es texto; nunca se limpian aquí.
--    raw_id es nuestro número de fila (la fuente puede repetir su propio id).
-- -------------------------------------------------------------------------------------
create table source_online_orders (
  raw_id           bigserial primary key,
  order_id         text,
  customer_name    text,
  email            text,
  phone            text,
  ordered_at       text,
  product          text,
  wine_style       text,
  amount_eur       text,
  shipping_city    text,
  newsletter_optin text,
  loaded_at        timestamptz not null default now()
);

create table source_store_tickets (
  raw_id          bigserial primary key,
  ticket_id       text,
  sold_at         text,
  customer_email  text,
  product         text,
  wine_style      text,
  amount_eur      text,
  loaded_at       timestamptz not null default now()
);

create table source_tasting_signups (
  raw_id        bigserial primary key,
  signup_id     text,
  full_name     text,
  mobile        text,
  city          text,
  tasting       text,
  signed_up_on  text,
  whatsapp_ok   text,
  loaded_at     timestamptz not null default now()
);

-- -------------------------------------------------------------------------------------
-- 1. LA PERSONA. contact_id lo crea el CRM, no pertenece a ninguna fuente y no cambia nunca.
--    El email es un atributo para encontrar a alguien, no su clave.
-- -------------------------------------------------------------------------------------
create table contact (
  contact_id              bigserial primary key,
  email_norm              text unique,            -- email principal, normalizado
  phone_norm              text,                   -- móvil normalizado (+34XXXXXXXXX)
  display_name            text,                   -- nombre tal y como se muestra
  name_norm               text,                   -- nombre para comparar (minúsculas, sin tildes)
  city                    text,
  consent_email           boolean not null default false,
  consent_email_date      date,
  consent_email_source    text,                   -- de qué fila sale el consentimiento
  consent_whatsapp        boolean not null default false,
  consent_whatsapp_date   date,
  consent_whatsapp_source text,
  merged_into             bigint references contact(contact_id),  -- si está "muerto", apunta al superviviente
  merged_at               timestamptz,
  created_at              timestamptz not null default now()
);
create index on contact (phone_norm);
create index on contact (name_norm, city);
create index on contact (merged_into);

-- Tabla de enlace: qué fila de qué fuente se convirtió en qué persona, y con qué regla.
-- Cada fila de fuente tiene exactamente una fila aquí (contact_id null = no se pudo resolver).
create table contact_source_link (
  link_id              bigserial primary key,
  contact_id           bigint references contact(contact_id),
  source_name          text not null,
  source_row_id        bigint not null,           -- raw_id de la tabla fuente
  source_natural_id    text,                      -- id que usa la fuente (WEB-..., T-..., C-...)
  match_method         text not null check (match_method in
                         ('new_contact','email_exact','phone_exact','phone_diff_email',
                          'review_queue','duplicate_row','unresolved')),
  match_pass           int  not null,
  match_score          numeric(3,2),
  flagged              boolean not null default false,
  original_contact_id  bigint references contact(contact_id), -- si una fusión lo movió, de dónde venía
  resolved_at          timestamptz not null default now(),
  unique (source_name, source_row_id)
);
create index on contact_source_link (contact_id);

-- Pasada 4: coincidencias débiles (nombre + ciudad). NO se fusionan: se revisan a mano.
create table identity_review (
  review_id             bigserial primary key,
  source_name           text not null,
  source_row_id         bigint not null,
  new_contact_id        bigint references contact(contact_id),
  candidate_contact_id  bigint references contact(contact_id),
  reason                text not null,
  status                text not null default 'pending' check (status in ('pending','merged','rejected')),
  created_at            timestamptz not null default now(),
  unique (source_name, source_row_id, candidate_contact_id)
);

-- -------------------------------------------------------------------------------------
-- 2. LO QUE PASA: muchas filas por persona, cada una con fecha. Compras, catas.
-- -------------------------------------------------------------------------------------
create table interaction (
  interaction_id  bigserial primary key,
  contact_id      bigint not null references contact(contact_id),
  occurred_at     date not null,
  type            text not null check (type in ('online_order','store_purchase','tasting_signup')),
  is_purchase     boolean not null,
  amount_eur      numeric(10,2),
  channel         text not null,      -- web, tienda, cata
  detail          text,               -- producto o nombre de la cata
  wine_style      text,
  source_name     text not null,
  source_row_id   bigint not null,
  unique (source_name, source_row_id)
);
create index on interaction (contact_id, occurred_at desc);

-- Segmentos: se guarda la REGLA (JSON), nunca la lista de personas.
create table segment (
  segment_id   bigserial primary key,
  name         text not null,
  description  text,
  definition   jsonb not null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

-- =====================================================================================
--  NORMALIZACIÓN: funciones puras. Si un valor no se puede leer devuelven NULL; nunca adivinan.
-- =====================================================================================

-- Email: quitar espacios y pasar a minúsculas. NO quitamos puntos ni "+etiquetas" de Gmail:
-- serían suposiciones sobre el proveedor de cada uno.
create function norm_email(raw text) returns text language sql immutable as $$
  select case when e ~ '^[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}$' then e end
  from (select lower(btrim(raw)) as e) x
$$;

-- Móvil español: quitar todo lo que no sea dígito, aceptar 34/0034 delante, exigir 9 dígitos
-- que empiecen por 6 o 7. Resultado siempre en un solo formato: +34XXXXXXXXX.
create function norm_phone(raw text) returns text language sql immutable as $$
  select case
    when d ~ '^[67][0-9]{8}$'       then '+34' || d
    when d ~ '^34[67][0-9]{8}$'     then '+' || d
    when d ~ '^0034[67][0-9]{8}$'   then '+' || substr(d, 3)
  end
  from (select regexp_replace(coalesce(raw, ''), '[^0-9]', '', 'g') as d) x
$$;

-- Nombre: sólo para comparar. Minúsculas, sin tildes, espacios colapsados.
-- Si contiene dígitos (p.ej. un teléfono escrito en el campo nombre) no es un nombre: NULL.
create function norm_name(raw text) returns text language sql immutable as $$
  select case when n = '' or n ~ '[0-9]' then null else n end
  from (select btrim(regexp_replace(
                 translate(lower(coalesce(raw, '')), 'áàäâãéèëêíìïîóòöôõúùüûñç', 'aaaaaeeeeiiiiooooouuuunc'),
               '\s+', ' ', 'g')) as n) x
$$;

-- Fecha: acepta dd/mm/yyyy o yyyy-mm-dd. Cualquier otra cosa (o una fecha imposible) = NULL.
create function parse_date(raw text) returns date language plpgsql immutable as $$
declare s text := btrim(coalesce(raw, ''));
begin
  if s ~ '^\d{4}-\d{2}-\d{2}$' then return to_date(s, 'YYYY-MM-DD')::date; end if;
  if s ~ '^\d{2}/\d{2}/\d{4}$' then
    -- to_date es permisivo (32/01 -> 01/02); comprobamos que la fecha vuelve igual
    if to_char(to_date(s, 'DD/MM/YYYY'), 'DD/MM/YYYY') = s then return to_date(s, 'DD/MM/YYYY'); end if;
  end if;
  return null;
exception when others then
  return null;
end $$;

create function parse_amount(raw text) returns numeric language sql immutable as $$
  select case when btrim(raw) ~ '^\d+(\.\d{1,2})?$' then btrim(raw)::numeric end
$$;

-- Fecha de referencia del CRM: la última fecha con actividad en los datos.
-- Así los números (recencia, "inactivos") son reproducibles aunque pase el tiempo.
create function crm_as_of() returns date language sql stable as $$
  select coalesce(max(occurred_at), current_date) from interaction
$$;

-- =====================================================================================
--  VISTA DE TRABAJO: todas las filas de las tres fuentes, con sus valores normalizados.
--  (La normalización se hace "de camino" al registro único; la fuente no se toca.)
-- =====================================================================================
create view v_source_rows as
  select 'online_orders'::text as source_name, raw_id as source_row_id, order_id as natural_id,
         norm_email(email) as email_norm, norm_phone(phone) as phone_norm,
         norm_name(customer_name) as name_norm, btrim(customer_name) as display_name,
         btrim(shipping_city) as city, parse_date(ordered_at) as occurred_at,
         'online_order'::text as itype, true as is_purchase, parse_amount(amount_eur) as amount_eur,
         'web'::text as channel, product as detail, wine_style,
         case lower(btrim(newsletter_optin)) when 'si' then true when 'sí' then true when 'no' then false end as consent_email,
         null::boolean as consent_whatsapp,
         md5(concat_ws('|', order_id, customer_name, email, phone, ordered_at, product, wine_style, amount_eur, shipping_city, newsletter_optin)) as row_hash
  from source_online_orders
  union all
  select 'store_tickets', raw_id, ticket_id,
         norm_email(customer_email), null, null, null, null, parse_date(sold_at),
         'store_purchase', true, parse_amount(amount_eur), 'tienda', product, wine_style,
         null, null,
         md5(concat_ws('|', ticket_id, sold_at, customer_email, product, wine_style, amount_eur))
  from source_store_tickets
  union all
  select 'tasting_signups', raw_id, signup_id,
         null, norm_phone(mobile), norm_name(full_name),
         case when norm_name(full_name) is null then null else btrim(full_name) end,
         btrim(city), parse_date(signed_up_on),
         'tasting_signup', false, null, 'cata', tasting, null,
         null,
         case upper(btrim(whatsapp_ok)) when 'S' then true when 'N' then false end,
         md5(concat_ws('|', signup_id, full_name, mobile, city, tasting, signed_up_on, whatsapp_ok))
  from source_tasting_signups;

-- Todos los teléfonos conocidos de cada persona viva (de cualquiera de sus filas)
create view v_contact_phone as
  select distinct coalesce(c.merged_into, c.contact_id) as contact_id, r.phone_norm
  from contact_source_link l
  join v_source_rows r on r.source_name = l.source_name and r.source_row_id = l.source_row_id
  join contact c on c.contact_id = l.contact_id
  where r.phone_norm is not null;

-- =====================================================================================
--  RESOLUCIÓN DE IDENTIDAD · 5 pasadas, de la señal más fuerte a la más débil.
--  Sólo procesa filas que aún no tienen enlace: ejecutarla dos veces no duplica nada.
-- =====================================================================================
-- Atributos y consentimiento de cada persona viva, recalculados desde sus filas de origen.
create function refresh_contact_attributes() returns void language plpgsql as $$
begin
  -- Atributos de la persona viva: el dato más reciente de sus fuentes gana.
  update contact c set
    phone_norm   = coalesce((select r.phone_norm from contact_source_link l join v_source_rows r using (source_name, source_row_id)
                              where l.contact_id = c.contact_id and r.phone_norm is not null order by r.occurred_at desc nulls last limit 1), c.phone_norm),
    display_name = coalesce((select initcap(lower(regexp_replace(r.display_name, '\s+', ' ', 'g'))) from contact_source_link l join v_source_rows r using (source_name, source_row_id)
                              where l.contact_id = c.contact_id and r.display_name is not null order by r.occurred_at desc nulls last limit 1), c.display_name),
    name_norm    = coalesce((select r.name_norm from contact_source_link l join v_source_rows r using (source_name, source_row_id)
                              where l.contact_id = c.contact_id and r.name_norm is not null order by r.occurred_at desc nulls last limit 1), c.name_norm),
    city         = coalesce((select r.city from contact_source_link l join v_source_rows r using (source_name, source_row_id)
                              where l.contact_id = c.contact_id and r.city is not null order by r.occurred_at desc nulls last limit 1), c.city)
  where c.merged_into is null;

  -- Consentimiento: la última respuesta registrada en cada canal manda (y se guarda de dónde sale).
  update contact c set
    consent_email = coalesce(x.consent_email, false), consent_email_date = x.occurred_at, consent_email_source = x.src
  from contact c2
  left join lateral (select r.consent_email, r.occurred_at, r.source_name || ' ' || r.natural_id as src
                     from contact_source_link l join v_source_rows r using (source_name, source_row_id)
                     where l.contact_id = c2.contact_id and r.consent_email is not null
                     order by r.occurred_at desc, r.source_row_id desc limit 1) x on true
  where c.contact_id = c2.contact_id and c.merged_into is null;

  update contact c set
    consent_whatsapp = coalesce(x.consent_whatsapp, false), consent_whatsapp_date = x.occurred_at, consent_whatsapp_source = x.src
  from contact c2
  left join lateral (select r.consent_whatsapp, r.occurred_at, r.source_name || ' ' || r.natural_id as src
                     from contact_source_link l join v_source_rows r using (source_name, source_row_id)
                     where l.contact_id = c2.contact_id and r.consent_whatsapp is not null
                     order by r.occurred_at desc, r.source_row_id desc limit 1) x on true
  where c.contact_id = c2.contact_id and c.merged_into is null;

end $$;

create function run_resolution() returns table(match_method text, rows_resolved bigint)
language plpgsql as $$
declare
  rec record;
  new_id bigint;
begin
  drop table if exists pending, dup;
  -- Trabajamos sobre las filas pendientes (sin enlace), ya normalizadas.
  create temp table pending on commit drop as
    select r.* from v_source_rows r
    where not exists (select 1 from contact_source_link l
                      where l.source_name = r.source_name and l.source_row_id = r.source_row_id);

  -- Pasada 0 · Duplicados exactos: misma fuente, mismo contenido que otra fila anterior.
  -- Se enlazan después a la misma persona que la original, pero no crean interacción.
  create temp table dup on commit drop as
    select p.source_name, p.source_row_id, p.natural_id,
           (select min(o.source_row_id) from v_source_rows o
             where o.source_name = p.source_name and o.row_hash = p.row_hash
               and o.source_row_id < p.source_row_id) as original_row_id
    from pending p;
  delete from dup where original_row_id is null;
  delete from pending p using dup d where d.source_name = p.source_name and d.source_row_id = p.source_row_id;

  -- Pasada 1 · Email normalizado exacto. Confianza alta: se une automáticamente.
  -- a) el email ya pertenece a alguien
  insert into contact_source_link (contact_id, source_name, source_row_id, source_natural_id, match_method, match_pass, match_score)
  select coalesce(c.merged_into, c.contact_id), p.source_name, p.source_row_id, p.natural_id, 'email_exact', 1, 1.00
  from pending p join contact c on c.email_norm = p.email_norm
  where p.email_norm is not null;
  -- b) email nuevo: el CRM crea un contact_id (con la primera fila, por fecha) y une el resto
  for rec in
    select p.email_norm from pending p
    where p.email_norm is not null
      and not exists (select 1 from contact_source_link l where l.source_name = p.source_name and l.source_row_id = p.source_row_id)
    group by p.email_norm order by min(p.occurred_at), min(p.source_row_id)
  loop
    insert into contact (email_norm) values (rec.email_norm) returning contact_id into new_id;
    insert into contact_source_link (contact_id, source_name, source_row_id, source_natural_id, match_method, match_pass, match_score)
    select new_id, p.source_name, p.source_row_id, p.natural_id,
           case when row_number() over (order by p.occurred_at, p.source_name, p.source_row_id) = 1 then 'new_contact' else 'email_exact' end,
           case when row_number() over (order by p.occurred_at, p.source_name, p.source_row_id) = 1 then 5 else 1 end,
           1.00
    from pending p where p.email_norm = rec.email_norm;
  end loop;
  delete from pending p using contact_source_link l where l.source_name = p.source_name and l.source_row_id = p.source_row_id;

  -- Pasada 2 · Sin email, teléfono normalizado exacto. Confianza alta: se une.
  -- Si el teléfono lo tienen varias personas vivas, va a la más antigua (la que sobrevivirá en la pasada 3).
  insert into contact_source_link (contact_id, source_name, source_row_id, source_natural_id, match_method, match_pass, match_score)
  select (select min(cp.contact_id) from v_contact_phone cp where cp.phone_norm = p.phone_norm),
         p.source_name, p.source_row_id, p.natural_id, 'phone_exact', 2, 1.00
  from pending p
  where p.email_norm is null and p.phone_norm is not null
    and exists (select 1 from v_contact_phone cp where cp.phone_norm = p.phone_norm);
  delete from pending p using contact_source_link l where l.source_name = p.source_name and l.source_row_id = p.source_row_id;

  -- Pasada 3 · Mismo teléfono, emails distintos. Confianza media: se fusiona y se marca.
  -- Sobrevive el contact_id más antiguo; el otro queda vivo en la tabla apuntando al superviviente.
  for rec in
    select cp.phone_norm, min(cp.contact_id) as survivor, array_agg(cp.contact_id) as ids
    from v_contact_phone cp group by cp.phone_norm having count(distinct cp.contact_id) > 1
  loop
    update contact_source_link l
       set original_contact_id = coalesce(l.original_contact_id, l.contact_id),
           contact_id = rec.survivor, match_method = 'phone_diff_email', match_pass = 3,
           match_score = 0.80, flagged = true
     where l.contact_id = any(rec.ids) and l.contact_id <> rec.survivor;
    update interaction set contact_id = rec.survivor where contact_id = any(rec.ids) and contact_id <> rec.survivor;
    update identity_review set candidate_contact_id = rec.survivor where candidate_contact_id = any(rec.ids) and candidate_contact_id <> rec.survivor;
    update contact set merged_into = rec.survivor, merged_at = now()
     where contact_id = any(rec.ids) and contact_id <> rec.survivor;
    -- si alguien ya apuntaba a un muerto, que apunte directamente al superviviente
    update contact set merged_into = rec.survivor where merged_into = any(rec.ids) and merged_into <> rec.survivor;
  end loop;

  perform refresh_contact_attributes();   -- para que la pasada 4 pueda comparar nombres y ciudades

  -- Pasada 4 · Mismo nombre normalizado + misma ciudad, sin email ni teléfono en común.
  -- Confianza baja: NO se fusiona. Se crea su propio contacto y va a la cola de revisión.
  for rec in
    select p.*, (select min(c.contact_id) from contact c
                  where c.merged_into is null and c.name_norm = p.name_norm and c.city = p.city) as candidate
    from pending p
    where p.name_norm is not null and p.city is not null
    order by p.occurred_at, p.source_row_id
  loop
    continue when rec.candidate is null;
    -- si otra fila del mismo móvil ya creó contacto en esta pasada, se une a él
    if exists (select 1 from contact_source_link l where l.source_name = rec.source_name and l.source_row_id = rec.source_row_id) then
      continue;
    end if;
    insert into contact default values returning contact_id into new_id;
    insert into contact_source_link (contact_id, source_name, source_row_id, source_natural_id, match_method, match_pass, match_score)
    values (new_id, rec.source_name, rec.source_row_id, rec.natural_id, 'review_queue', 4, 0.50);
    insert into identity_review (source_name, source_row_id, new_contact_id, candidate_contact_id, reason)
    values (rec.source_name, rec.source_row_id, new_id, rec.candidate,
            'Mismo nombre y ciudad (' || rec.name_norm || ', ' || rec.city || '), sin email ni teléfono en común');
    if rec.phone_norm is not null then
      insert into contact_source_link (contact_id, source_name, source_row_id, source_natural_id, match_method, match_pass, match_score)
      select new_id, p.source_name, p.source_row_id, p.natural_id, 'phone_exact', 2, 1.00
      from pending p where p.phone_norm = rec.phone_norm and p.source_row_id <> rec.source_row_id
        and not exists (select 1 from contact_source_link l where l.source_name = p.source_name and l.source_row_id = p.source_row_id);
    end if;
  end loop;
  delete from pending p using contact_source_link l where l.source_name = p.source_name and l.source_row_id = p.source_row_id;

  -- Pasada 5 · Nada coincide: es una persona nueva. Las filas con el mismo móvil son la misma.
  for rec in
    select coalesce(p.phone_norm, p.source_name || ':' || p.source_row_id) as k
    from pending p
    where p.phone_norm is not null or p.name_norm is not null
    group by 1 order by min(p.occurred_at), min(p.source_row_id)
  loop
    insert into contact default values returning contact_id into new_id;
    insert into contact_source_link (contact_id, source_name, source_row_id, source_natural_id, match_method, match_pass, match_score)
    select new_id, p.source_name, p.source_row_id, p.natural_id,
           case when row_number() over (order by p.occurred_at, p.source_row_id) = 1 then 'new_contact' else 'phone_exact' end,
           case when row_number() over (order by p.occurred_at, p.source_row_id) = 1 then 5 else 2 end,
           1.00
    from pending p where coalesce(p.phone_norm, p.source_name || ':' || p.source_row_id) = rec.k;
  end loop;
  delete from pending p using contact_source_link l where l.source_name = p.source_name and l.source_row_id = p.source_row_id;

  -- Pasada 4 (segunda vuelta) · Una fila sólo con nombre y ciudad puede haber creado persona nueva
  -- en la pasada 5 a la vez que su "gemela" con teléfono. Si ahora hay otra persona viva con el
  -- mismo nombre y ciudad, se marca para revisión. Tampoco aquí se fusiona nada.
  perform refresh_contact_attributes();
  for rec in
    select l.link_id, l.contact_id, l.source_name, l.source_row_id, r.name_norm, r.city,
           (select min(c.contact_id) from contact c
             where c.merged_into is null and c.contact_id <> l.contact_id
               and c.name_norm = r.name_norm and c.city = r.city) as candidate
    from contact_source_link l
    join v_source_rows r using (source_name, source_row_id)
    where l.match_method = 'new_contact' and r.email_norm is null and r.phone_norm is null
      and r.name_norm is not null and r.city is not null
      and not exists (select 1 from identity_review ir where ir.source_name = l.source_name and ir.source_row_id = l.source_row_id)
  loop
    continue when rec.candidate is null;
    update contact_source_link set match_method = 'review_queue', match_pass = 4, match_score = 0.50 where link_id = rec.link_id;
    insert into identity_review (source_name, source_row_id, new_contact_id, candidate_contact_id, reason)
    values (rec.source_name, rec.source_row_id, rec.contact_id, rec.candidate,
            'Mismo nombre y ciudad (' || rec.name_norm || ', ' || rec.city || '), sin email ni teléfono en común');
  end loop;

  -- Lo que queda no tiene ningún identificador (ticket anónimo, teléfono escrito en el nombre…)
  insert into contact_source_link (contact_id, source_name, source_row_id, source_natural_id, match_method, match_pass, match_score)
  select null, p.source_name, p.source_row_id, p.natural_id, 'unresolved', 5, null from pending p;

  -- Duplicados exactos: a la misma persona que su fila original
  insert into contact_source_link (contact_id, source_name, source_row_id, source_natural_id, match_method, match_pass, match_score)
  select l.contact_id, d.source_name, d.source_row_id, d.natural_id, 'duplicate_row', 0, 1.00
  from dup d join contact_source_link l on l.source_name = d.source_name and l.source_row_id = d.original_row_id;

  -- Interacciones: una por fila enlazada (los duplicados no cuentan dos veces)
  insert into interaction (contact_id, occurred_at, type, is_purchase, amount_eur, channel, detail, wine_style, source_name, source_row_id)
  select coalesce(c.merged_into, c.contact_id), r.occurred_at, r.itype, r.is_purchase, r.amount_eur, r.channel, r.detail, r.wine_style,
         r.source_name, r.source_row_id
  from contact_source_link l
  join contact c on c.contact_id = l.contact_id
  join v_source_rows r on r.source_name = l.source_name and r.source_row_id = l.source_row_id
  where l.match_method <> 'duplicate_row' and r.occurred_at is not null
  on conflict (source_name, source_row_id) do nothing;

  perform refresh_contact_attributes();

  return query select l.match_method, count(*) from contact_source_link l group by l.match_method order by 2 desc;
end $$;

-- Para depurar: borra toda la resolución (no las fuentes) y deja que run_resolution() empiece de cero.
create function reset_resolution() returns void language sql as $$
  truncate identity_review, interaction, contact_source_link, contact restart identity cascade;
$$;

-- =====================================================================================
--  ATRIBUTOS DERIVADOS: calculados de los datos, nunca escritos a mano.
-- =====================================================================================
create view contact_profile as
with m as (
  select c.contact_id,
    count(*) filter (where i.is_purchase)                                   as purchases,
    coalesce(sum(i.amount_eur) filter (where i.is_purchase), 0)             as total_value,
    min(i.occurred_at) filter (where i.is_purchase)                         as first_purchase_at,
    max(i.occurred_at) filter (where i.is_purchase)                         as last_purchase_at,
    count(*) filter (where i.is_purchase and i.occurred_at > crm_as_of() - 365) as purchases_12m,
    count(*) filter (where i.type = 'tasting_signup')                       as tastings,
    max(i.occurred_at)                                                       as last_interaction_at,
    (select i2.wine_style from interaction i2 where i2.contact_id = c.contact_id and i2.wine_style is not null
      group by i2.wine_style order by count(*) desc, max(i2.occurred_at) desc limit 1) as preferred_style,
    (select array_agg(distinct l.source_name order by l.source_name) from contact_source_link l where l.contact_id = c.contact_id) as sources
  from contact c left join interaction i on i.contact_id = c.contact_id
  where c.merged_into is null
  group by c.contact_id
)
select c.contact_id, c.display_name, c.email_norm, c.phone_norm, c.city,
  c.consent_email, c.consent_email_date, c.consent_whatsapp, c.consent_whatsapp_date,
  m.purchases, m.total_value, m.first_purchase_at, m.last_purchase_at, m.purchases_12m, m.tastings,
  m.last_interaction_at, m.preferred_style, coalesce(m.sources, '{}') as sources,
  crm_as_of() - m.last_purchase_at   as recency_days,
  crm_as_of() - m.first_purchase_at  as days_since_first_purchase,
  case
    when m.purchases = 0                          then 'prospect'   -- ha venido a una cata, nunca ha comprado
    when crm_as_of() - m.last_purchase_at > 270   then 'lapsed'     -- más de 9 meses sin comprar
    when m.purchases >= 2                         then 'repeat'     -- ha repetido
    else 'customer'                                                 -- una compra, reciente
  end as lifecycle_stage,
  case when m.purchases > 0 then ntile(10) over (partition by (m.purchases > 0) order by m.total_value) end as value_decile,
  (c.email_norm is not null and c.consent_email)        as email_reachable,
  (c.phone_norm is not null and c.consent_whatsapp)     as whatsapp_reachable
from contact c join m using (contact_id);

-- Cuántas filas resolvió cada pasada
create view v_resolution_counts as
  select match_pass, match_method, count(*) as source_rows
  from contact_source_link group by match_pass, match_method;

-- Emails que reúnen nombres de pila distintos: probable email familiar compartido
create view v_suspect_shared_email as
  select c.contact_id, c.email_norm, array_agg(distinct split_part(r.name_norm, ' ', 1)) as first_names
  from contact c
  join contact_source_link l on l.contact_id = c.contact_id
  join v_source_rows r using (source_name, source_row_id)
  where c.merged_into is null and r.name_norm is not null
  group by c.contact_id, c.email_norm
  having count(distinct split_part(r.name_norm, ' ', 1)) > 1;

-- =====================================================================================
--  SEGMENTOS: la regla (JSON) se ejecuta cada vez. El consentimiento NO es un filtro opcional:
--  va fijo al final de la consulta, según el canal. Nadie puede incluir a quien no consintió.
--  Criterios admitidos (todos opcionales salvo channel):
--   channel: "email" | "whatsapp"
--   lifecycle: ["prospect","customer","repeat","lapsed"]
--   min_purchases, max_purchases, min_total_value
--   min_recency_days, max_recency_days            (días desde la última compra)
--   min_days_since_first, max_days_since_first    (días desde la primera compra)
--   top_value_decile: true                        (el 10% que más gasta)
--   preferred_style: "tinto" | "blanco" | ...
--   has_source / lacks_source: "online_orders" | "store_tickets" | "tasting_signups"
-- =====================================================================================
create function segment_members(def jsonb)
returns setof contact_profile language sql stable as $$
  select p.* from contact_profile p
  where (def->'lifecycle' is null or jsonb_array_length(def->'lifecycle') = 0
         or p.lifecycle_stage in (select jsonb_array_elements_text(def->'lifecycle')))
    and (def->>'min_purchases' is null or p.purchases >= (def->>'min_purchases')::int)
    and (def->>'max_purchases' is null or p.purchases <= (def->>'max_purchases')::int)
    and (def->>'min_total_value' is null or p.total_value >= (def->>'min_total_value')::numeric)
    and (def->>'min_recency_days' is null or p.recency_days >= (def->>'min_recency_days')::int)
    and (def->>'max_recency_days' is null or p.recency_days <= (def->>'max_recency_days')::int)
    and (def->>'min_days_since_first' is null or p.days_since_first_purchase >= (def->>'min_days_since_first')::int)
    and (def->>'max_days_since_first' is null or p.days_since_first_purchase <= (def->>'max_days_since_first')::int)
    and (coalesce((def->>'top_value_decile')::boolean, false) = false or p.value_decile = 10)
    and (def->>'preferred_style' is null or p.preferred_style = def->>'preferred_style')
    and (def->>'has_source' is null or (def->>'has_source') = any(p.sources))
    and (def->>'lacks_source' is null or not ((def->>'lacks_source') = any(p.sources)))
    -- ---- regla fija de consentimiento y alcanzabilidad: siempre, para cualquier segmento ----
    and case coalesce(def->>'channel', 'email')
          when 'whatsapp' then p.whatsapp_reachable
          else p.email_reachable
        end
  order by p.total_value desc, p.contact_id
$$;

create function segment_count(def jsonb) returns bigint language sql stable as $$
  select count(*) from segment_members(def)
$$;

-- =====================================================================================
--  CALIDAD DE DATOS: los seis números, cada uno con su denominador.
-- =====================================================================================
create function data_quality() returns jsonb language sql stable as $$
  with p as (select * from contact_profile),
       t as (select count(*) as n from p)
  select jsonb_build_object(
    'as_of',                 crm_as_of(),
    'contacts_total',        (select n from t),
    'usable_email',          (select count(*) from p where email_norm is not null),
    'with_consent',          (select count(*) from p where email_reachable or whatsapp_reachable),
    'with_email_consent',    (select count(*) from p where email_reachable),
    'with_whatsapp_consent', (select count(*) from p where whatsapp_reachable),
    'source_rows_total',     (select count(*) from contact_source_link),
    'source_rows_joined',    (select count(*) from contact_source_link where match_method in ('email_exact','phone_exact','phone_diff_email')),
    'contacts_merged',       (select count(*) from contact where merged_into is not null),
    'duplicate_rows',        (select count(*) from contact_source_link where match_method = 'duplicate_row'),
    'unresolved_rows',       (select count(*) from contact_source_link where match_method = 'unresolved'),
    'stale_24m',             (select count(*) from p where last_interaction_at is null or last_interaction_at < crm_as_of() - interval '24 months'),
    'unreachable',           (select count(*) from p where not email_reachable and not whatsapp_reachable),
    'review_pending',        (select count(*) from identity_review where status = 'pending'),
    'suspect_shared_email',  (select count(*) from v_suspect_shared_email)
  )
$$;

-- =====================================================================================
--  PERMISOS. La app sólo habla con la base de datos desde el servidor, con la clave secreta
--  (service_role). Activamos RLS sin políticas: la clave pública (anon) no puede leer nada.
-- =====================================================================================
alter table source_online_orders   enable row level security;
alter table source_store_tickets   enable row level security;
alter table source_tasting_signups enable row level security;
alter table contact                enable row level security;
alter table contact_source_link    enable row level security;
alter table identity_review        enable row level security;
alter table interaction            enable row level security;
alter table segment                enable row level security;

do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant usage on schema public to service_role;
    grant all on all tables in schema public to service_role;
    grant all on all sequences in schema public to service_role;
    grant execute on all functions in schema public to service_role;
  end if;
  -- La clave pública no debe leer nada (ni siquiera las vistas, que no respetan RLS).
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all on all tables in schema public from anon;
    revoke execute on all functions in schema public from anon, public;
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke all on all tables in schema public from authenticated;
    revoke execute on all functions in schema public from authenticated;
  end if;
end $$;
