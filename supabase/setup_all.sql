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


-- ============================ DATOS ============================
-- Generado por scripts/build_seed.py a partir de /data/*.csv. No editar a mano.
-- Carga las filas tal y como llegaron (texto sin limpiar).

truncate source_online_orders restart identity cascade;
insert into source_online_orders (order_id, customer_name, email, phone, ordered_at, product, wine_style, amount_eur, shipping_city, newsletter_optin) values
('WEB-10327', 'Adrián Rubio Fernández', '  adrian.rubio@example.net ', '+34 605 460 397', '2026-01-10', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Getafe', 'no'),
('WEB-10494', 'Íñigo Iglesias Sánchez', 'Inigo.iglesias@mail.example.net', '684-343-965', '2025-07-16', 'Amontillado x2', 'generoso', '46.90', 'Tres Cantos', 'si'),
('WEB-10139', 'VÍCTOR PÉREZ PÉREZ', '  victor.perez@mail.example.net ', '(658) 073 039', '2025-05-21', 'Fino de Jerez x1', 'generoso', '14.90', 'Madrid', 'si'),
('WEB-10334', 'Javier Gómez García', 'JAVIER.GOMEZ@EXAMPLE.COM', '+34 621 935 392', '2026-04-09', 'Godello x1', 'blanco', '21.90', 'Majadahonda', 'si'),
('WEB-10023', 'Alba  Moreno Gómez', '  alba.moreno@mail.example.net ', '+34 656 620 209', '2025-03-25', 'Toro roble x3', 'tinto', '43.90', 'Tres Cantos', 'si'),
('WEB-10435', 'Begoña Castillo Pérez', '  begona.castillo@example.com ', '0034636107974', '2025-01-11', 'Cava brut nature x6', 'espumoso', '70.90', 'Pozuelo', 'no'),
('WEB-10514', 'Julia Serrano Nunez', 'JULIA.SERRANO@CORREO.EXAMPLE.COM', '(686) 878 376', '2026-08-10', 'Cava brut nature x1', 'espumoso', '15.90', 'Alcobendas', 'si'),
('WEB-10301', 'Javier Sanz Cortes', 'JAVIER.SANZ@EXAMPLE.ORG', '639 31 32 83', '2026-09-12', 'Rosado Cigales x3', 'rosado', '34.90', 'Tres Cantos', 'no'),
('WEB-10263', 'Rocío Ramos Díaz', 'Rocio.ramos@correo.example.com', '0034637588521', '2026-10-28', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Leganés', 'no'),
('WEB-10007', 'maría molina ortiz', 'MARIA.MOLINA@MAIL.EXAMPLE.NET', '677-367-274', '2024-03-02', 'Fino de Jerez x6', 'generoso', '64.90', 'Getafe', 'si'),
('WEB-10473', 'Laura Garcia Gil', 'Laura.garcia@correo.example.com', '697-494-759', '2024-05-24', 'Albariño x12', 'blanco', '172.90', 'Getafe', 'si'),
('WEB-10597', 'Adrian Mendez Calvo', '  adrian.mendez@example.org ', '+34 665 638 109', '2026-07-11', 'Txakoli x2', 'blanco', '28.90', 'Getafe', 'si'),
('WEB-10492', 'Íñigo Iglesias Sánchez', '  inigo.iglesias@mail.example.net ', '684 34 39 65', '2024-01-23', 'Bierzo mencía x2', 'tinto', '34.90', 'Tres Cantos', 'si'),
('WEB-10486', 'DANIEL BLANCO GIL', 'DANIEL.BLANCO@CORREO.EXAMPLE.COM', '0034674818096', '2025-08-24', 'Fino de Jerez x6', 'generoso', '64.90', 'Leganés', 'si'),
('WEB-10204', 'Álvaro Cano Navarro', 'alvaro.cano@mail.example.net', '(674) 692 068', '2025-03-03', 'Bierzo mencía x1', 'tinto', '19.90', 'Madrid', 'si'),
('WEB-10064', 'Lucía Serrano Romero', 'lucia.serrano@mail.example.net', '669 53 85 22', '2025-07-15', 'Albariño x3', 'blanco', '46.90', 'Las Rozas', 'no'),
('WEB-10271', 'Raquel Guerrero Moreno', 'RAQUEL.GUERRERO@EXAMPLE.NET', '0034694254194', '2025-09-19', 'Rosado de Navarra x6', 'rosado', '58.90', 'Majadahonda', 'si'),
('WEB-10458', 'Elena Iglesias Álvarez', 'elena.iglesias@example.net', '0034610249200', '2024-09-15', 'Fino de Jerez x12', 'generoso', '124.90', 'Leganés', 'si'),
('WEB-10427', 'Marta Marin Lopez', 'marta.marin@example.net', '617067880', '2024-02-17', 'Cava brut nature x3', 'espumoso', '37.90', 'Tres Cantos', 'si'),
('WEB-10333', 'Javier Gómez García', '  javier.gomez@example.com ', '621 93 53 92', '2025-01-21', 'Priorat joven x12', 'tinto', '232.90', 'Majadahonda', 'si'),
('WEB-10099', 'Mario Martinez Medina', '  mario.martinez@example.com ', '(663) 248 519', '2024-04-02', 'Rosado de Navarra x1', 'rosado', '13.90', 'Majadahonda', 'si'),
('WEB-10443', 'MARTÍN GÓMEZ GIL', 'martin.gomez@correo.example.com', '+34 655 785 032', '2026-11-05', 'Priorat joven x3', 'tinto', '61.90', 'Alcobendas', 'si'),
('WEB-10045', 'Mario  García Cortés', 'mario.garcia@mail.example.net', '+34 680 691 814', '2025-06-25', 'Champagne brut x6', 'espumoso', '238.90', 'Pozuelo', 'si'),
('WEB-10059', 'IVÁN PRIETO SERRANO', 'Ivan.prieto@example.org', '696-921-659', '2026-11-11', 'Toro roble x6', 'tinto', '82.90', 'Leganés', 'si'),
('WEB-10137', 'Victor Perez Perez', 'VICTOR.PEREZ@MAIL.EXAMPLE.NET', '658-073-039', '2024-07-14', 'Amontillado x2', 'generoso', '46.90', 'Madrid', 'si'),
('WEB-10349', 'Ana Martínez Marín', 'Ana.martinez@mail.example.net', '637578340', '2026-11-02', 'Rioja reserva x1', 'tinto', '26.90', 'Las Rozas', 'no'),
('WEB-10456', 'Tomás Gómez Ruiz', 'Tomas.gomez@mail.example.net', '+34 637 356 490', '2026-04-11', 'Rioja reserva x6', 'tinto', '136.90', 'Getafe', 'si'),
('WEB-10577', 'Nuria Lozano Mendez', '  nuria.lozano@mail.example.net ', '0034614030888', '2024-06-20', 'Godello x3', 'blanco', '55.90', 'Leganés', 'si'),
('WEB-10292', 'raquel vázquez gil', '', '608 83 97 53', '2024-04-04', 'Toro roble x3', 'tinto', '43.90', 'Las Rozas', 'no'),
('WEB-10467', 'María Fernández Cortés', 'MARIA.FERNANDEZ@EXAMPLE.ORG', '664415954', '2026-10-26', 'Rosado de Navarra x2', 'rosado', '22.90', 'Leganés', 'no'),
('WEB-10507', 'Ramón  Ortiz Torres', 'ramon.ortiz@example.org', '611 09 74 49', '2024-12-09', 'Albariño x3', 'blanco', '46.90', 'Pozuelo', 'si'),
('WEB-10540', 'Pablo Vazquez Navarro', 'pablo.vazquez@correo.example.com', '(625) 513 978', '2026-10-27', 'Txakoli x6', 'blanco', '76.90', 'Leganés', 'si'),
('WEB-10586', 'Daniel Álvarez Blanco', 'DANIEL.ALVAREZ@EXAMPLE.COM', '0034634355972', '2026-03-13', 'Ribera crianza x12', 'tinto', '196.90', 'Las Rozas', 'no'),
('WEB-10605', 'María  Álvarez García', 'MARIA.ALVAREZ@EXAMPLE.COM', '(665) 799 607', '2026-04-10', 'Rosado Cigales x2', 'rosado', '24.90', 'Majadahonda', 'si'),
('WEB-10103', 'Raquel Navarro Blanco', 'RAQUEL.NAVARRO@CORREO.EXAMPLE.COM', '+34 609 234 348', '2024-03-09', 'Cava brut nature x1', 'espumoso', '15.90', 'Pozuelo', 'no'),
('WEB-10563', 'Raquel Ramos Torres', '  raquel.ramos@correo.example.com ', '0034629497900', '2024-10-07', 'Albariño x1', 'blanco', '18.90', 'Majadahonda', 'si'),
('WEB-10576', 'nuria lozano méndez', '  nuria.lozano@mail.example.net ', '614030888', '2024-05-26', 'Godello x1', 'blanco', '21.90', 'Leganés', 'si'),
('WEB-10332', 'Javier Gomez Garcia', 'javier.gomez@example.com', '621 93 53 92', '2024-03-09', 'Albariño x2', 'blanco', '32.90', 'Majadahonda', 'si'),
('WEB-10369', 'Paula Guerrero Blanco', 'paula.guerrero@mail.example.net', '+34 668 679 678', '2024-04-26', 'Priorat joven x3', 'tinto', '61.90', 'Getafe', 'si'),
('WEB-10273', 'Jorge Garrido Méndez', 'jorge.garrido@mail.example.net', '694 34 35 90', '2024-05-03', 'Rosado Cigales x3', 'rosado', '34.90', 'Las Rozas', 'si'),
('WEB-10142', 'Inés  Rubio Ramos', '  ines.rubio@mail.example.net ', '(691) 388 822', '2025-03-20', 'Ribera crianza x6', 'tinto', '100.90', 'Madrid', 'no'),
('WEB-10336', 'Sergio Sánchez Muñoz', '', '607 96 25 31', '2025-08-18', 'Pedro Ximénez x6', 'generoso', '112.90', 'Las Rozas', 'si'),
('WEB-10548', 'sergio ortiz vázquez', 'sergio.ortiz@mail.example.net', '637411628', '2025-05-18', 'Rosado Cigales x3', 'rosado', '34.90', 'Pozuelo', 'si'),
('WEB-10342', 'daniel santos garrido', '  daniel.santos@example.com ', '0034652870936', '2024-07-16', 'Cava brut nature x6', 'espumoso', '70.90', 'Madrid', 'no'),
('WEB-10418', 'Adrián  Díaz Navarro', 'adrian.diaz@example.net', '626 41 70 92', '2026-06-26', 'Ribera crianza x2', 'tinto', '36.90', 'Getafe', 'no'),
('WEB-10004', 'Begoña Iglesias Castillo', 'Begona.iglesias@example.net', '653 67 62 75', '2025-05-08', 'Toro roble x3', 'tinto', '43.90', 'Majadahonda', 'no'),
('WEB-10380', 'Mario Iglesias López', 'Mario.iglesias@example.org', '612 73 25 90', '2025-03-22', 'Pedro Ximénez x2', 'generoso', '40.90', 'Madrid', 'si'),
('WEB-10533', 'Diego Castillo Vazquez', 'diego98@correo.example.com', '668 97 80 58', '2025-04-06', 'Champagne brut x6', 'espumoso', '238.90', 'Leganés', 'si'),
('WEB-10391', 'claudia romero ortiz', 'CLAUDIA.ROMERO@MAIL.EXAMPLE.NET', '0034686142966', '2025-05-16', 'Fino de Jerez x2', 'generoso', '24.90', 'Pozuelo', 'no'),
('WEB-10523', 'Inés  Iglesias Muñoz', 'ines.iglesias@example.net', '+34 684 916 872', '2024-04-29', 'Godello x3', 'blanco', '55.90', 'Tres Cantos', 'no'),
('WEB-10156', 'Ainhoa Guerrero Castillo', 'ainhoa.guerrero@example.com', '628-358-634', '2025-11-13', 'Amontillado x6', 'generoso', '130.90', 'Tres Cantos', 'no'),
('WEB-10487', 'Daniel Blanco Gil', 'daniel.blanco@correo.example.com', '674818096', '2026-11-09', 'Rioja reserva x3', 'tinto', '70.90', 'Leganés', 'si'),
('WEB-10502', 'ROCÍO SERRANO MÉNDEZ', 'rocio.serrano@example.com', '0034635372444', '2025-12-21', 'Bierzo mencía x1', 'tinto', '19.90', 'Pozuelo', 'si'),
('WEB-10346', 'daniel santos garrido', 'daniel.santos@example.com', '+34 652 870 936', '2025-08-31', 'Champagne brut x3', 'espumoso', '121.90', 'Madrid', 'no'),
('WEB-10238', 'Irene Guerrero Gil', 'irene.guerrero@correo.example.com', '(686) 603 535', '2024-06-16', 'Cava brut nature x3', 'espumoso', '37.90', 'Tres Cantos', 'si'),
('WEB-10608', 'ANDRÉS PÉREZ GARRIDO', 'ANDRES.PEREZ@EXAMPLE.NET', '+34 602 639 534', '2025-03-29', 'Champagne brut x3', 'espumoso', '121.90', 'Majadahonda', 'si'),
('WEB-10277', 'Lucía Calvo Domínguez', 'LUCIA.CALVO@EXAMPLE.COM', '+34 680 993 434', '2024-11-29', 'Txakoli x6', 'blanco', '76.90', 'Leganés', 'si'),
('WEB-10525', 'Inés  Iglesias Muñoz', 'Ines.iglesias@example.net', '0034684916872', '2025-06-12', 'Ribera crianza x2', 'tinto', '36.90', 'Tres Cantos', 'no'),
('WEB-10522', 'Ines Iglesias Munoz', 'ines.iglesias@example.net', '684 91 68 72', '2024-01-19', 'Toro roble x1', 'tinto', '17.90', 'Tres Cantos', 'no'),
('WEB-10345', 'Daniel Santos Garrido', 'daniel.santos@example.com', '652 87 09 36', '2025-04-26', 'Rosado de Navarra x6', 'rosado', '58.90', 'Madrid', 'no'),
('WEB-10129', 'RAMÓN MEDINA DÍAZ', 'Ramon.medina@correo.example.com', '663666307', '2024-10-05', 'Rosado de Navarra x3', 'rosado', '31.90', 'Tres Cantos', 'si'),
('WEB-10436', 'Inés Blanco Álvarez', 'INES.BLANCO@MAIL.EXAMPLE.NET', '631-790-738', '2025-09-16', 'Champagne brut x6', 'espumoso', '238.90', 'Leganés', 'no'),
('WEB-10426', 'Adrian Ramos Gomez', 'adrian.ramos@correo.example.com', '0034624328220', '2025-09-01', 'Ribera crianza x3', 'tinto', '52.90', 'Las Rozas', 'no'),
('WEB-10214', 'MARÍA RAMOS CASTILLO', '  maria.ramos@example.net ', '0034625980681', '2024-09-21', 'Rosado Cigales x2', 'rosado', '24.90', 'Getafe', 'si'),
('WEB-10428', 'ANDRÉS LÓPEZ DOMÍNGUEZ', 'andres.lopez@example.com', '676-687-657', '2025-01-11', 'Rosado de Navarra x1', 'rosado', '13.90', 'Las Rozas', 'no'),
('WEB-10176', 'Claudia Cano Torres', 'Claudia.cano@mail.example.net', '0034685480765', '2024-06-24', 'Godello x2', 'blanco', '38.90', 'Tres Cantos', 'no'),
('WEB-10607', 'Ramón Blanco Prieto', 'ramon.blanco@example.com', '636 08 04 33', '2026-01-14', 'Rosado Cigales x3', 'rosado', '34.90', 'Pozuelo', 'no'),
('WEB-10046', 'Ainhoa Moreno Domínguez', '  ainhoa.moreno@correo.example.com ', '(653) 054 066', '2026-11-03', 'Cava brut nature x2', 'espumoso', '26.90', 'Majadahonda', 'si'),
('WEB-10138', 'Víctor Pérez Pérez', 'Victor.perez@mail.example.net', '+34 658 073 039', '2024-09-25', 'Pedro Ximénez x3', 'generoso', '58.90', 'Madrid', 'si'),
('WEB-10035', 'Irene Sanz Castillo', 'irene.sanz@example.net', '+34 665 774 559', '2026-10-12', 'Bierzo mencía x6', 'tinto', '94.90', 'Alcobendas', 'si'),
('WEB-10077', 'Ramón Romero Ruiz', 'Ramon.romero@example.net', '(631) 082 836', '2026-01-30', 'Champagne brut x2', 'espumoso', '82.90', 'Getafe', 'no'),
('WEB-10086', 'ROCÍO GIL SANTOS', 'ROCIO.GIL@EXAMPLE.COM', '681 20 73 27', '2026-11-03', 'Fino de Jerez x6', 'generoso', '64.90', 'Pozuelo', 'si'),
('WEB-10350', 'Ruben Martinez Ortiz', 'ruben.martinez@correo.example.com', '648 56 54 95', '2024-06-19', 'Pedro Ximénez x1', 'generoso', '22.90', 'Las Rozas', 'no'),
('WEB-10031', 'Víctor Lozano Sánchez', 'VICTOR.LOZANO@CORREO.EXAMPLE.COM', '+34 673 139 481', '2026-09-11', 'Godello x3', 'blanco', '55.90', 'Getafe', 'si'),
('WEB-10364', 'Mario Nunez Gil', 'Mario.nunez@mail.example.net', '643-302-849', '2025-05-09', 'Ribera crianza x6', 'tinto', '100.90', 'Las Rozas', 'si'),
('WEB-10079', 'Rocio Gil Santos', 'ROCIO.GIL@EXAMPLE.COM', '(681) 207 327', '2024-01-11', 'Bierzo mencía x12', 'tinto', '184.90', 'Pozuelo', 'si'),
('WEB-10130', 'Ramón Medina Díaz', 'ramon.medina@correo.example.com', '+34 663 666 307', '2026-03-25', 'Rosado de Navarra x6', 'rosado', '58.90', 'Tres Cantos', 'si'),
('WEB-10159', 'Sofia Lopez Guerrero', 'sofia.lopez@mail.example.net', '(669) 703 765', '2024-12-04', 'Pedro Ximénez x3', 'generoso', '58.90', 'Majadahonda', 'si'),
('WEB-10268', 'Raquel Guerrero Moreno', 'Raquel.guerrero@example.net', '694 25 41 94', '2024-09-14', 'Rosado Cigales x3', 'rosado', '34.90', 'Majadahonda', 'si'),
('WEB-10326', 'Adrián Rubio Fernández', 'Adrian.rubio@example.net', '605460397', '2025-07-25', 'Rosado Cigales x6', 'rosado', '64.90', 'Getafe', 'no'),
('WEB-10065', 'LAURA MORENO GARRIDO', 'laura.moreno@example.org', '618-407-684', '2024-02-04', 'Rosado de Navarra x2', 'rosado', '22.90', 'Majadahonda', 'si'),
('WEB-10219', 'Alba Guerrero Gil', 'Alba.guerrero@example.com', '617 16 05 03', '2024-10-06', 'Albariño x2', 'blanco', '32.90', 'Alcobendas', 'si'),
('WEB-10310', 'Álvaro  Domínguez Pérez', 'ALVARO.DOMINGUEZ@EXAMPLE.ORG', '(640) 186 340', '2025-11-05', 'Amontillado x1', 'generoso', '25.90', 'Alcobendas', 'si'),
('WEB-10210', 'Oscar Martinez Cano', 'oscar.martinez@example.net', '690668276', '2025-07-24', 'Toro roble x6', 'tinto', '82.90', 'Madrid', 'no'),
('WEB-10074', 'RAMÓN ROMERO RUIZ', '  ramon.romero@example.net ', '+34 631 082 836', '2024-03-17', 'Rosado Cigales x12', 'rosado', '124.90', 'Getafe', 'no'),
('WEB-10108', 'RAMÓN MARTÍNEZ PÉREZ', 'RAMON.MARTINEZ@CORREO.EXAMPLE.COM', '+34 616 452 549', '2024-06-25', 'Rosado Cigales x3', 'rosado', '34.90', 'Las Rozas', 'no'),
('WEB-10583', 'daniel álvarez blanco', 'daniel.alvarez@example.com', '634 35 59 72', '2024-10-09', 'Champagne brut x3', 'espumoso', '121.90', 'Las Rozas', 'no'),
('WEB-10256', 'carmen castro muñoz', 'carmen.castro@example.net', '(622) 578 787', '2026-06-30', 'Rosado de Navarra x6', 'rosado', '58.90', 'Majadahonda', 'no'),
('WEB-10311', 'adrián ortiz medina', 'ADRIAN.ORTIZ@EXAMPLE.ORG', '664 29 89 66', '2025-04-30', 'Rosado Cigales x3', 'rosado', '34.90', 'Tres Cantos', 'no'),
('WEB-10546', 'SERGIO ORTIZ VÁZQUEZ', 'Sergio.ortiz@mail.example.net', '(637) 411 628', '2024-12-04', 'Rosado Cigales x2', 'rosado', '24.90', 'Pozuelo', 'si'),
('WEB-10191', 'Hugo Santos Moreno', 'hugo.santos@correo.example.com', '642 43 47 31', '2025-08-30', 'Champagne brut x3', 'espumoso', '121.90', 'Pozuelo', 'no'),
('WEB-10402', 'claudia cano garcía', 'claudia.cano@example.net', '(630) 122 180', '2025-09-28', 'Toro roble x1', 'tinto', '17.90', 'Madrid', 'si'),
('WEB-10580', 'noelia muñoz calvo', 'Noelia.munoz@example.com', '+34 617 194 893', '2024-11-15', 'Rosado de Navarra x2', 'rosado', '22.90', 'Pozuelo', 'si'),
('WEB-10572', 'SERGIO PRIETO CASTILLO', 'SERGIO.PRIETO@CORREO.EXAMPLE.COM', '0034677616054', '2024-11-27', 'Bierzo mencía x3', 'tinto', '49.90', 'Leganés', 'si'),
('WEB-10189', 'HUGO SANTOS MORENO', '  hugo.santos@correo.example.com ', '642 43 47 31', '2024-08-19', 'Albariño x6', 'blanco', '88.90', 'Pozuelo', 'no'),
('WEB-10090', 'Julia  Sanz Romero', 'julia.sanz@example.net', '631-965-730', '2025-04-11', 'Verdejo Rueda x3', 'blanco', '31.90', 'Tres Cantos', 'no'),
('WEB-10260', 'Sergio  Gil Sanz', 'sergio.gil@example.com', '+34 614 575 816', '2024-03-10', 'Rioja reserva x1', 'tinto', '26.90', 'Alcobendas', 'si'),
('WEB-10356', 'Adrián Gil Medina', 'ADRIAN.GIL@EXAMPLE.ORG', '+34 646 694 847', '2025-01-25', 'Pedro Ximénez x2', 'generoso', '40.90', 'Tres Cantos', 'si'),
('WEB-10312', 'Adrian Ortiz Medina', '  adrian.ortiz@example.org ', '(664) 298 966', '2025-04-30', 'Toro roble x1', 'tinto', '17.90', 'Tres Cantos', 'no'),
('WEB-10565', 'Raquel Ramos Torres', 'raquel.ramos@correo.example.com', '+34 629 497 900', '2025-08-31', 'Txakoli x6', 'blanco', '76.90', 'Majadahonda', 'si'),
('WEB-10344', 'Daniel Santos Garrido', 'daniel.santos@example.com', '652870936', '2025-03-01', 'Champagne brut x1', 'espumoso', '43.90', 'Madrid', 'no'),
('WEB-10048', 'JORGE MÉNDEZ MUÑOZ', 'jorge.mendez@correo.example.com', '(686) 840 772', '2024-11-14', 'Txakoli x2', 'blanco', '28.90', 'Leganés', 'si'),
('WEB-10325', 'Adrián  Rubio Fernández', 'adrian.rubio@example.net', '605460397', '2025-05-04', 'Cava brut nature x3', 'espumoso', '37.90', 'Getafe', 'no'),
('WEB-10322', 'Rubén Álvarez Díaz', 'ruben.alvarez@example.org', '0034604140330', '2026-04-25', 'Albariño x6', 'blanco', '88.90', 'Alcobendas', 'no'),
('WEB-10106', 'MARTA MUÑOZ LÓPEZ', 'marta.munoz@example.org', '+34 681 424 783', '2025-03-07', 'Verdejo Rueda x1', 'blanco', '13.90', 'Leganés', 'si'),
('WEB-10006', 'ADRIÁN PÉREZ CORTÉS', 'ADRIAN.PEREZ@EXAMPLE.NET', '+34 698 180 919', '2026-10-07', 'Champagne brut x3', 'espumoso', '121.90', 'Pozuelo', 'si'),
('WEB-10515', 'jorge santos garcía', 'JORGE.SANTOS@CORREO.EXAMPLE.COM', '647786315', '2024-05-03', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Las Rozas', 'si'),
('WEB-10319', 'MARTÍN DÍAZ MÉNDEZ', '  martin.diaz@mail.example.net ', '(628) 331 801', '2024-06-16', 'Rioja reserva x1', 'tinto', '26.90', 'Pozuelo', 'si'),
('WEB-10371', 'Paula Guerrero Blanco', 'Paula.guerrero@mail.example.net', '668 67 96 78', '2024-10-18', 'Verdejo Rueda x1', 'blanco', '13.90', 'Getafe', 'si'),
('WEB-10484', 'Daniel Blanco Gil', 'DANIEL.BLANCO@CORREO.EXAMPLE.COM', '674-818-096', '2024-02-01', 'Toro roble x3', 'tinto', '43.90', 'Leganés', 'si'),
('WEB-10600', 'CARMEN MOLINA ORTIZ', 'Carmen.molina@correo.example.com', '655 44 84 39', '2024-02-02', 'Corpinnat reserva x6', 'espumoso', '148.90', 'Tres Cantos', 'no'),
('WEB-10259', 'Marta Torres Castro', 'Marta.torres@example.com', '(645) 640 180', '2025-01-05', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Tres Cantos', 'si'),
('WEB-10434', 'BEGOÑA CASTILLO PÉREZ', 'begona.castillo@example.com', '0034636107974', '2024-12-23', 'Fino de Jerez x2', 'generoso', '24.90', 'Pozuelo', 'no'),
('WEB-10207', 'Begoña Navarro Romero', '  begona.navarro@example.com ', '+34 621 661 141', '2026-10-31', 'Priorat joven x3', 'tinto', '61.90', 'Majadahonda', 'si'),
('WEB-10438', 'Laura Méndez Santos', 'LAURA.MENDEZ@EXAMPLE.COM', '692 94 99 63', '2024-02-06', 'Albariño x3', 'blanco', '46.90', 'Madrid', 'no'),
('WEB-10234', 'JULIA MARÍN LOZANO', 'JULIA.MARIN@EXAMPLE.ORG', '+34 689 799 898', '2026-08-07', 'Albariño x1', 'blanco', '18.90', 'Majadahonda', 'si'),
('WEB-10560', 'Raquel Iglesias Ortiz', 'Raquel.iglesias@example.org', '666-658-376', '2025-08-04', 'Cava brut nature x1', 'espumoso', '15.90', 'Majadahonda', 'si'),
('WEB-10518', 'Jorge Santos Garcia', '  jorge.santos@correo.example.com ', '+34 647 786 315', '2024-08-13', 'Godello x1', 'blanco', '21.90', 'Las Rozas', 'si'),
('WEB-10278', 'Lucía  Calvo Domínguez', 'LUCIA.CALVO@EXAMPLE.COM', '0034680993434', '2025-08-15', 'Ribera crianza x2', 'tinto', '36.90', 'Leganés', 'si'),
('WEB-10243', 'María Cortés Ortiz', '  maria.cortes@example.net ', '0034698787826', '2026-01-24', 'Pedro Ximénez x6', 'generoso', '112.90', 'Pozuelo', 'si'),
('WEB-10411', 'ÁLVARO GARRIDO CALVO', 'ALVARO.GARRIDO@CORREO.EXAMPLE.COM', '+34 661 509 056', '2026-07-24', 'Bierzo mencía x6', 'tinto', '94.90', 'Getafe', 'si'),
('WEB-10071', 'Alba Lozano García', 'Alba.lozano@example.net', '0034605342754', '2024-06-23', 'Txakoli x2', 'blanco', '28.90', 'Getafe', 'si'),
('WEB-10135', 'José Díaz Calvo', '  jose.diaz@correo.example.com ', '628903498', '2026-11-26', 'Ribera crianza x3', 'tinto', '52.90', 'Leganés', 'si'),
('WEB-10182', 'María López Molina', '  maria.lopez@example.org ', '640-959-759', '2024-12-01', 'Bierzo mencía x2', 'tinto', '34.90', 'Getafe', 'si'),
('WEB-10209', 'RUBÉN ROMERO GARCÍA', '  ruben.romero@example.org ', '652 89 64 49', '2024-11-15', 'Rosado Cigales x2', 'rosado', '24.90', 'Tres Cantos', 'si'),
('WEB-10134', 'José  Díaz Calvo', '  jose.diaz@correo.example.com ', '+34 628 903 498', '2026-09-03', 'Champagne brut x3', 'espumoso', '121.90', 'Leganés', 'si'),
('WEB-10036', 'rubén núñez gómez', '  ruben.nunez@mail.example.net ', '+34 601 824 946', '2024-09-05', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Las Rozas', 'no'),
('WEB-10616', 'Diego Castillo Vazquez', 'diego.castillo@example.org', '668 97 80 58', '2024-01-08', 'Champagne brut x6', 'espumoso', '238.90', 'Leganés', 'si'),
('WEB-10541', 'LAURA MARÍN DÍAZ', 'LAURA.MARIN@EXAMPLE.COM', '662-680-258', '2026-10-09', 'Pedro Ximénez x3', 'generoso', '58.90', 'Pozuelo', 'no'),
('WEB-10394', 'Íñigo Ruiz García', 'INIGO.RUIZ@EXAMPLE.COM', '652707232', '2026-10-14', 'Rioja reserva x6', 'tinto', '136.90', 'Pozuelo', 'no'),
('WEB-10594', 'Adrian Mendez Calvo', 'adrian.mendez@example.org', '665-638-109', '2025-09-27', 'Verdejo Rueda x1', 'blanco', '13.90', 'Getafe', 'si'),
('WEB-10228', 'Ainhoa Romero Guerrero', '  ainhoa81@example.com ', '614547000', '2024-07-30', 'Toro roble x2', 'tinto', '30.90', 'Majadahonda', 'si'),
('WEB-10470', 'Andres Serrano Alvarez', 'andres.serrano@example.org', '+34 697 063 197', '2024-01-10', 'Bierzo mencía x3', 'tinto', '49.90', 'Getafe', 'no'),
('WEB-10187', 'Laura Molina Castillo', '  laura.molina@example.com ', '686-718-421', '2026-01-28', 'Rosado de Navarra x1', 'rosado', '13.90', 'Alcobendas', 'si'),
('WEB-10400', 'José Blanco Gómez', 'JOSE.BLANCO@EXAMPLE.NET', '648126397', '2026-08-12', 'Txakoli x6', 'blanco', '76.90', 'Alcobendas', 'si'),
('WEB-10097', 'Adrián  Prieto Iglesias', 'Adrian.prieto@correo.example.com', '632 84 28 55', '2024-03-27', 'Godello x6', 'blanco', '106.90', 'Madrid', 'si'),
('WEB-10424', 'Adrián Ramos Gómez', 'adrian.ramos@correo.example.com', '624-328-220', '2024-11-28', 'Ribera crianza x1', 'tinto', '20.90', 'Las Rozas', 'no'),
('WEB-10254', 'Raquel Serrano Vázquez', 'RAQUEL82@CORREO.EXAMPLE.COM', '(611) 438 949', '2026-08-20', 'Cava brut nature x6', 'espumoso', '70.90', 'Getafe', 'si'),
('WEB-10317', 'Jorge  Torres Muñoz', 'jorge.torres@mail.example.net', '667-004-602', '2025-06-15', 'Bierzo mencía x3', 'tinto', '49.90', 'Leganés', 'si'),
('WEB-10421', 'Rocío Muñoz Garrido', 'ROCIO.MUNOZ@EXAMPLE.NET', '0034686540689', '2025-01-20', 'Fino de Jerez x2', 'generoso', '24.90', 'Leganés', 'si'),
('WEB-10598', 'Claudia López Pérez', 'javier.santos@example.com', '671-508-716', '2024-04-13', 'Pedro Ximénez x6', 'generoso', '112.90', 'Pozuelo', 'si'),
('WEB-10038', 'irene muñoz santos', '  irene.munoz@correo.example.com ', '0034633906977', '2024-01-25', 'Rosado de Navarra x12', 'rosado', '112.90', 'Tres Cantos', 'si'),
('WEB-10040', 'Irene Muñoz Santos', 'irene.munoz@correo.example.com', '633906977', '2025-12-23', 'Rosado Cigales x6', 'rosado', '64.90', 'Tres Cantos', 'si'),
('WEB-10174', 'carmen ortiz medina', 'carmen.ortiz@example.net', '0034664851745', '2026-11-03', 'Albariño x3', 'blanco', '46.90', 'Tres Cantos', 'si'),
('WEB-10030', 'Noelia Fernández Navarro', 'NOELIA.FERNANDEZ@CORREO.EXAMPLE.COM', '653127928', '2026-10-24', 'Albariño x6', 'blanco', '88.90', 'Pozuelo', 'si'),
('WEB-10081', 'Rocío  Gil Santos', 'rocio.gil@example.com', '681-207-327', '2025-12-03', 'Bierzo mencía x3', 'tinto', '49.90', 'Pozuelo', 'si'),
('WEB-10303', 'Íñigo Sánchez Santos', 'INIGO.SANCHEZ@EXAMPLE.ORG', '0034641634143', '2025-03-19', 'Verdejo Rueda x1', 'blanco', '13.90', 'Las Rozas', 'si'),
('WEB-10198', 'Inés Gómez Ortiz', '  ines.gomez@mail.example.net ', '0034616523186', '2025-09-22', 'Pedro Ximénez x1', 'generoso', '22.90', 'Las Rozas', 'si'),
('WEB-10414', 'Irene  Álvarez Pérez', 'IRENE.ALVAREZ@EXAMPLE.ORG', '636 02 83 67', '2024-11-10', 'Albariño x3', 'blanco', '46.90', 'Majadahonda', 'si'),
('WEB-10057', 'Ivan Prieto Serrano', 'ivan.prieto@example.org', '+34 696 921 659', '2026-03-24', 'Fino de Jerez x3', 'generoso', '34.90', 'Leganés', 'si'),
('WEB-10330', 'Adrián Rubio Fernández', 'adrian.rubio@example.net', '605 46 03 97', '2026-04-30', 'Cava brut nature x1', 'espumoso', '15.90', 'Getafe', 'no'),
('WEB-10339', 'HUGO CASTILLO GIL', '  hugo.castillo@mail.example.net ', '0034641784732', '2025-03-26', 'Rosado de Navarra x2', 'rosado', '22.90', 'Las Rozas', 'si'),
('WEB-10596', 'Adrián Méndez Calvo', '  adrian.mendez@example.org ', '665-638-109', '2026-04-06', 'Txakoli x2', 'blanco', '28.90', 'Getafe', 'si'),
('WEB-10279', 'ADRIÁN FERNÁNDEZ SERRANO', 'Adrian.fernandez@example.net', '+34 691 017 928', '2024-12-19', 'Amontillado x1', 'generoso', '25.90', 'Tres Cantos', 'si'),
('WEB-10521', 'noelia torres álvarez', 'noelia.torres@example.org', '608-936-471', '2025-08-20', 'Amontillado x1', 'generoso', '25.90', 'Las Rozas', 'si'),
('WEB-10012', 'BEGOÑA PRIETO GUERRERO', '  begona.prieto@example.net ', '(631) 147 624', '2025-05-10', 'Verdejo Rueda x1', 'blanco', '13.90', 'Tres Cantos', 'no'),
('WEB-10397', 'Julia Moreno Lozano', '  julia.moreno@example.net ', '647 53 50 31', '2025-04-27', 'Fino de Jerez x6', 'generoso', '64.90', 'Leganés', 'no'),
('WEB-10318', 'Jorge Torres Munoz', 'jorge.torres@mail.example.net', '667004602', '2026-08-18', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Leganés', 'si'),
('WEB-10343', 'Daniel Santos Garrido', 'daniel.santos@example.com', '0034652870936', '2024-07-25', 'Amontillado x1', 'generoso', '25.90', 'Madrid', 'no'),
('WEB-10381', 'Mario Iglesias Lopez', 'mario.iglesias@example.org', '612732590', '2025-06-19', 'Verdejo Rueda x1', 'blanco', '13.90', 'Madrid', 'si'),
('WEB-10172', 'jorge calvo méndez', 'Jorge96@example.com', '+34 616 700 972', '2026-05-02', 'Pedro Ximénez x3', 'generoso', '58.90', 'Pozuelo', 'si'),
('WEB-10354', 'Adrián Gil Medina', 'adrian.gil@example.org', '646 69 48 47', '2024-09-28', 'Pedro Ximénez x3', 'generoso', '58.90', 'Tres Cantos', 'si'),
('WEB-10001', 'begoña iglesias castillo', 'Begona.iglesias@example.net', '0034653676275', '2024-05-20', 'Amontillado x2', 'generoso', '46.90', 'Majadahonda', 'no'),
('WEB-10480', 'Laura García Gil', 'laura.garcia@', '+34 697 494 759', '2026-03-03', 'Albariño x6', 'blanco', '88.90', 'Getafe', 'si'),
('WEB-10098', 'Adrian Prieto Iglesias', 'adrian.prieto@correo.example.com', '632-842-855', '2024-12-19', 'Rosado Cigales x6', 'rosado', '64.90', 'Madrid', 'si'),
('WEB-10062', 'Lucía Serrano Romero', '  lucia.serrano@mail.example.net ', '669 53 85 22', '2024-10-17', 'Albariño x2', 'blanco', '32.90', 'Las Rozas', 'no'),
('WEB-10032', 'Lucia Munoz Rubio', '  lucia.munoz@mail.example.net ', '+34 603 629 934', '2025-05-22', 'Cava brut nature x1', 'espumoso', '15.90', 'Alcobendas', 'si'),
('WEB-10584', 'Daniel Álvarez Blanco', '  daniel.alvarez@example.com ', '(634) 355 972', '2025-03-05', 'Ribera crianza x6', 'tinto', '100.90', 'Las Rozas', 'no'),
('WEB-10269', 'Raquel  Guerrero Moreno', 'raquel.guerrero@example.net', '694254194', '2025-01-12', 'Rosado Cigales x6', 'rosado', '64.90', 'Majadahonda', 'si'),
('WEB-10557', 'Elena  Medina Vázquez', 'elena.medina2@correo.example.com', '(677) 416 872', '2026-10-25', 'Fino de Jerez x3', 'generoso', '34.90', 'Madrid', 'si'),
('WEB-10230', 'Ainhoa Romero Guerrero', 'ainhoa81@example.com', '614547000', '2025-02-21', 'Bierzo mencía x6', 'tinto', '94.90', 'Majadahonda', 'si'),
('WEB-10027', 'noelia fernández navarro', 'noelia.fernandez@correo.example.com', '(653) 127 928', '2024-11-12', 'Txakoli x1', 'blanco', '16.90', 'Pozuelo', 'si'),
('WEB-10274', 'Jorge Garrido Méndez', 'jorge.garrido@mail.example.net', '694 34 35 90', '2025-06-03', 'Rosado Cigales x1', 'rosado', '14.90', 'Las Rozas', 'si'),
('WEB-10512', 'rubén torres lozano', 'ruben.torres@mail.example.net', '608-125-572', '2025-04-22', 'Rosado Cigales x3', 'rosado', '34.90', 'Getafe', 'no'),
('WEB-10485', 'Daniel Blanco Gil', 'Daniel.blanco@correo.example.com', '0034674818096', '2025-07-02', 'Priorat joven x6', 'tinto', '118.90', 'Leganés', 'si'),
('WEB-10293', 'Raquel Vázquez Gil', 'Raquel.vazquez@example.org', '+34 608 839 753', '2024-12-28', 'Rosado de Navarra x6', 'rosado', '58.90', 'Las Rozas', 'no'),
('WEB-10478', 'Laura García Gil', 'laura.garcia@correo.example.com', '(697) 494 759', '2025-12-13', 'Amontillado x3', 'generoso', '67.90', 'Getafe', 'si'),
('WEB-10390', 'Claudia  Romero Ortiz', 'claudia.romero@mail.example.net', '686142966', '2025-05-12', 'Rioja reserva x6', 'tinto', '136.90', 'Pozuelo', 'no'),
('WEB-10246', 'Julia Vázquez Rubio', 'julia.vazquez@example.com', '0034698502013', '2024-06-03', 'Champagne brut x6', 'espumoso', '238.90', 'Las Rozas', 'no'),
('WEB-10617', 'José Fernández Vázquez', 'jose.fernandez@example.org', '616 32 38 36', '2025-11-03', 'Rosado Cigales x3', 'rosado', '34.90', 'Las Rozas', 'si'),
('WEB-10100', 'Mario Martínez Medina', 'mario.martinez@example.com', '663 24 85 19', '2024-04-16', 'Pedro Ximénez x1', 'generoso', '22.90', 'Majadahonda', 'si'),
('WEB-10240', 'alba vázquez domínguez', 'alba.vazquez@example.org', '617-398-700', '2024-01-08', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Tres Cantos', 'no'),
('WEB-10528', 'irene domínguez ruiz', 'IRENE.DOMINGUEZ@CORREO.EXAMPLE.COM', '+34 652 478 809', '2025-07-14', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Leganés', 'no'),
('WEB-10247', 'Ainhoa  Molina Ortiz', '  ainhoa.molina@mail.example.net ', '670 33 60 11', '2024-07-02', 'Rosado Cigales x2', 'rosado', '24.90', 'Madrid', 'si'),
('WEB-10611', 'Martín  Lozano Muñoz', 'MARTIN.LOZANO@EXAMPLE.COM', '685-374-587', '2024-04-23', 'Rosado de Navarra x1', 'rosado', '13.90', 'Madrid', 'si'),
('WEB-10422', 'ROCÍO MUÑOZ GARRIDO', 'Rocio.munoz@example.net', '+34 686 540 689', '2026-05-14', 'Verdejo Rueda x6', 'blanco', '58.90', 'Leganés', 'si'),
('WEB-10249', 'Ainhoa Molina Ortiz', 'ainhoa.molina@mail.example.net', '670336011', '2025-06-28', 'Rosado Cigales x3', 'rosado', '34.90', 'Madrid', 'si'),
('WEB-10184', 'Nuria Perez Calvo', 'nuria.perez@example.net', '+34 634 287 149', '2026-10-25', 'Albariño x2', 'blanco', '32.90', 'Madrid', 'si'),
('WEB-10128', 'ramón medina díaz', 'Ramon.medina@correo.example.com', '0034663666307', '2024-02-17', 'Rosado Cigales x2', 'rosado', '24.90', 'Tres Cantos', 'si'),
('WEB-10056', 'Ivan Prieto Serrano', 'Ivan.prieto@example.org', '696921659', '2026-03-08', 'Toro roble x1', 'tinto', '17.90', 'Leganés', 'si'),
('WEB-10545', 'Tomas Vazquez Garcia', 'tomas.vazquez@correo.example.com', '617 82 53 62', '2026-03-07', 'Champagne brut x2', 'espumoso', '82.90', 'Las Rozas', 'si'),
('WEB-10382', 'maría gil álvarez', 'maria.gil@example.org', '0034657473230', '2024-05-11', 'Champagne brut x2', 'espumoso', '82.90', 'Leganés', 'si'),
('WEB-10076', 'Ramon Romero Ruiz', 'RAMON.ROMERO@EXAMPLE.NET', '+34 631 082 836', '2025-08-17', 'Toro roble x3', 'tinto', '43.90', 'Getafe', 'no'),
('WEB-10232', 'julia marín lozano', 'JULIA.MARIN@EXAMPLE.ORG', '(689) 799 898', '2024-06-25', 'Verdejo Rueda x2', 'blanco', '22.90', 'Majadahonda', 'si'),
('WEB-10457', 'TOMÁS GÓMEZ RUIZ', 'tomas.gomez@mail.example.net', '637-356-490', '2026-06-30', 'Godello x2', 'blanco', '38.90', 'Getafe', 'si'),
('WEB-10442', 'Hugo  Sánchez Rubio', 'Hugo.sanchez@example.org', '632-859-396', '2026-10-16', 'Verdejo Rueda x1', 'blanco', '13.90', 'Getafe', 'si'),
('WEB-10585', 'DANIEL ÁLVAREZ BLANCO', '  daniel.alvarez@example.com ', '634-355-972', '2025-06-04', 'Bierzo mencía x1', 'tinto', '19.90', 'Las Rozas', 'no'),
('WEB-10227', 'Tomás  Gil Marín', 'tomas.gil@example.org', '0034657804242', '2026-01-27', 'Rosado Cigales x2', 'rosado', '24.90', 'Alcobendas', 'si'),
('WEB-10200', 'Nuria  Álvarez Prieto', 'nuria.alvarez@example.org', '649045478', '2024-04-14', 'Bierzo mencía x3', 'tinto', '49.90', 'Alcobendas', 'si'),
('WEB-10558', 'Raquel  Iglesias Ortiz', 'Raquel76@mail.example.net', '666-658-376', '2024-05-28', 'Toro roble x1', 'tinto', '17.90', 'Majadahonda', 'si');
insert into source_online_orders (order_id, customer_name, email, phone, ordered_at, product, wine_style, amount_eur, shipping_city, newsletter_optin) values
('WEB-10535', 'Pablo Rubio Sanz', '  pablo.rubio@example.net ', '673-138-911', '2025-05-29', 'Toro roble x3', 'tinto', '43.90', 'Leganés', 'no'),
('WEB-10468', 'Noelia Medina García', 'noelia.medina2@example.net', '665 21 67 39', '2025-06-06', 'Verdejo Rueda x3', 'blanco', '31.90', 'Getafe', 'si'),
('WEB-10125', 'Víctor Lozano Castro', 'VICTOR.LOZANO@EXAMPLE.ORG', '0034691888689', '2026-11-21', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Tres Cantos', 'si'),
('WEB-10601', 'Diego  Domínguez Ramos', '  diego.dominguez@correo.example.com ', '+34 646 496 479', '2024-03-26', 'Amontillado x3', 'generoso', '67.90', 'Majadahonda', 'no'),
('WEB-10117', 'Noelia Alvarez Mendez', 'NOELIA.ALVAREZ@MAIL.EXAMPLE.NET', '629976558', '2025-09-13', 'Pedro Ximénez x3', 'generoso', '58.90', 'Las Rozas', 'no'),
('WEB-10341', 'Daniel  Santos Garrido', 'daniel.santos@example.com', '652 87 09 36', '2024-07-14', 'Champagne brut x1', 'espumoso', '43.90', 'Madrid', 'no'),
('WEB-10506', 'Nuria  Ortiz García', 'nuria.ortiz@example.net', '+34 678 661 713', '2025-03-20', 'Ribera crianza x3', 'tinto', '52.90', 'Tres Cantos', 'si'),
('WEB-10429', 'andrés lópez domínguez', 'andres.lopez@example.com', '0034676687657', '2025-10-14', 'Priorat joven x3', 'tinto', '61.90', 'Las Rozas', 'no'),
('WEB-10609', 'andrés pérez garrido', 'andres.perez@example.net', '602-639-534', '2026-01-26', 'Rioja reserva x3', 'tinto', '70.90', 'Majadahonda', 'si'),
('WEB-10537', 'Pablo  Rubio Sanz', '  pablo.rubio@example.net ', '673 13 89 11', '2026-03-18', 'Pedro Ximénez x3', 'generoso', '58.90', 'Leganés', 'no'),
('WEB-10053', 'Iván Prieto Serrano', 'ivan.prieto@example.org', '0034696921659', '2024-08-26', 'Cava brut nature x3', 'espumoso', '37.90', 'Leganés', 'si'),
('WEB-10569', 'ADRIÁN ÁLVAREZ BLANCO', 'adrian.alvarez@correo.example.com', '0034624234273', '2025-06-30', 'Bierzo mencía x3', 'tinto', '49.90', 'Tres Cantos', 'no'),
('WEB-10413', 'IRENE ÁLVAREZ PÉREZ', 'Irene.alvarez@example.org', '636 02 83 67', '2024-10-26', 'Rosado de Navarra x3', 'rosado', '31.90', 'Majadahonda', 'si'),
('WEB-10615', 'LAURA MEDINA LÓPEZ', 'laura90@mail.example.net', '660 80 26 95', '2026-07-02', 'Priorat joven x3', 'tinto', '61.90', 'Getafe', 'no'),
('WEB-10315', 'Laura López Gómez', 'LAURA.LOPEZ@CORREO.EXAMPLE.COM', '+34 617 643 856', '2025-06-16', 'Pedro Ximénez x1', 'generoso', '22.90', 'Alcobendas', 'si'),
('WEB-10029', 'Noelia Fernández Navarro', 'noelia.fernandez@correo.example.com', '653 12 79 28', '2025-09-10', 'Rosado Cigales x1', 'rosado', '14.90', 'Pozuelo', 'si'),
('WEB-10276', 'lucía calvo domínguez', 'lucia.calvo@example.com', '680 99 34 34', '2024-03-20', 'Txakoli x1', 'blanco', '16.90', 'Leganés', 'si'),
('WEB-10595', 'Adrián Méndez Calvo', 'ADRIAN.MENDEZ@EXAMPLE.ORG', '+34 665 638 109', '2026-02-07', 'Godello x6', 'blanco', '106.90', 'Getafe', 'si'),
('WEB-10211', 'óscar martínez cano', 'oscar.martinez@example.net', '690-668-276', '2025-08-10', 'Rioja reserva x2', 'tinto', '48.90', 'Madrid', 'no'),
('WEB-10089', 'Nuria  Molina Santos', 'nuria.molina@example.com', '692-256-452', '2025-03-11', 'Txakoli x1', 'blanco', '16.90', 'Leganés', 'no'),
('WEB-10233', 'Julia  Marín Lozano', 'julia.marin@example.org', '689799898', '2026-05-08', 'Godello x6', 'blanco', '106.90', 'Majadahonda', 'si'),
('WEB-10342', 'daniel santos garrido', '  daniel.santos@example.com ', '0034652870936', '2024-07-16', 'Cava brut nature x6', 'espumoso', '70.90', 'Madrid', 'no'),
('WEB-10592', 'Adrián Méndez Calvo', '  adrian.mendez@example.org ', '0034665638109', '2024-10-08', 'Fino de Jerez x3', 'generoso', '34.90', 'Getafe', 'si'),
('WEB-10172', 'jorge calvo méndez', 'Jorge96@example.com', '+34 616 700 972', '2026-05-02', 'Pedro Ximénez x3', 'generoso', '58.90', 'Pozuelo', 'si'),
('WEB-10316', 'Jorge Martínez Castillo', 'Jorge.martinez@correo.example.com', '(639) 933 485', '2025-04-22', 'Bierzo mencía x1', 'tinto', '19.90', 'Leganés', 'no'),
('WEB-10177', 'Diego Lozano Prieto', 'diego.lozano@correo.example.com', '+34 655 623 462', '2026-10-13', 'Rioja reserva x3', 'tinto', '70.90', 'Alcobendas', 'no'),
('WEB-10363', 'Mario Nunez Gil', '', '643302849', '2025-05-01', 'Rosado de Navarra x3', 'rosado', '31.90', 'Las Rozas', 'si'),
('WEB-10387', 'Rubén Gómez Sánchez', 'Ruben.gomez@example.org', '(698) 645 236', '2025-04-16', 'Pedro Ximénez x1', 'generoso', '22.90', 'Alcobendas', 'no'),
('WEB-10447', 'Maria Cano Castillo', 'maria.cano@example.org', '690-617-063', '2024-06-22', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Alcobendas', 'si'),
('WEB-10109', 'ramón martínez pérez', 'ramon.martinez@correo.example.com', '616 45 25 49', '2024-07-19', 'Rosado Cigales x6', 'rosado', '64.90', 'Las Rozas', 'no'),
('WEB-10208', 'Rubén  Romero García', 'Ruben.romero@example.org', '0034652896449', '2024-08-01', 'Txakoli x3', 'blanco', '40.90', 'Tres Cantos', 'si'),
('WEB-10479', 'Laura Garcia Gil', 'Laura.garcia@correo.example.com', '697-494-759', '2026-01-28', 'Verdejo Rueda x6', 'blanco', '58.90', 'Getafe', 'si'),
('WEB-10532', 'Nuria Domínguez Marín', 'Nuria.dominguez@example.org', '+34 661 506 740', '2025-09-24', 'Amontillado x6', 'generoso', '130.90', 'Pozuelo', 'no'),
('WEB-10352', 'Ruben Martinez Ortiz', 'Ruben.martinez@correo.example.com', '648-565-495', '2024-11-09', 'Amontillado x1', 'generoso', '25.90', 'Las Rozas', 'no'),
('WEB-10384', 'rubén gómez sánchez', '  ruben.gomez@example.org ', '(698) 645 236', '2024-01-10', 'Corpinnat reserva x2', 'espumoso', '52.90', 'Alcobendas', 'no'),
('WEB-10450', 'Marta Romero Medina', 'marta.romero@example.org', '0034626543379', '2025-02-21', 'Albariño x1', 'blanco', '18.90', 'Madrid', 'si'),
('WEB-10101', 'Mario Martínez Medina', 'mario.martinez@example.com', '+34 663 248 519', '2024-04-22', 'Fino de Jerez x6', 'generoso', '64.90', 'Majadahonda', 'si'),
('WEB-10323', 'ADRIÁN RUBIO FERNÁNDEZ', 'ADRIAN.RUBIO@EXAMPLE.NET', '+34 605 460 397', '2024-10-28', 'Champagne brut x6', 'espumoso', '238.90', 'Getafe', 'no'),
('WEB-10116', 'Noelia Alvarez Mendez', '  noelia.alvarez@mail.example.net ', '629976558', '2025-02-27', 'Toro roble x1', 'tinto', '17.90', 'Las Rozas', 'no'),
('WEB-10181', 'Daniel  Ramos Guerrero', 'daniel.ramos@example.com', '+34 620 389 928', '2025-07-14', 'Ribera crianza x2', 'tinto', '36.90', 'Madrid', 'si'),
('WEB-10603', 'diego domínguez ramos', '  diego.dominguez@correo.example.com ', '+34 646 496 479', '2025-12-22', 'Pedro Ximénez x6', 'generoso', '112.90', 'Majadahonda', 'no'),
('WEB-10148', 'Marta  Domínguez Ramos', '  marta.dominguez@mail.example.net ', '657-144-111', '2025-07-07', 'Fino de Jerez x3', 'generoso', '34.90', 'Alcobendas', 'no'),
('WEB-10167', 'Sofía Medina Marín', 'Sofia.medina@correo.example.com', '0034688319996', '2026-02-16', 'Ribera crianza x2', 'tinto', '36.90', 'Alcobendas', 'si'),
('WEB-10370', 'Paula  Guerrero Blanco', 'paula.guerrero@mail.example.net', '668 67 96 78', '2024-07-20', 'Albariño x3', 'blanco', '46.90', 'Getafe', 'si'),
('WEB-10297', 'raquel vázquez gil', '  raquel.vazquez@example.org ', '608-839-753', '2026-10-12', 'Priorat joven x3', 'tinto', '61.90', 'Las Rozas', 'no'),
('WEB-10147', 'MARTA DOMÍNGUEZ RAMOS', 'marta.dominguez@mail.example.net', '(657) 144 111', '2025-06-09', 'Rosado de Navarra x2', 'rosado', '22.90', 'Alcobendas', 'no'),
('WEB-10175', 'jorge ramos ramos', 'JORGE.RAMOS@EXAMPLE.ORG', '624-041-831', '2026-10-13', 'Rosado Cigales x1', 'rosado', '14.90', 'Las Rozas', 'no'),
('WEB-10395', 'JULIA MORENO LOZANO', 'julia.moreno@example.net', '+34 647 535 031', '2024-06-07', 'Amontillado x2', 'generoso', '46.90', 'Leganés', 'no'),
('WEB-10015', 'JORGE RAMOS CASTRO', 'Jorge.ramos@example.net', '(680) 372 422', '2025-08-19', 'Cava brut nature x3', 'espumoso', '37.90', 'Leganés', 'si'),
('WEB-10513', 'Julia Serrano Núñez', '  julia.serrano@correo.example.com ', '0034686878376', '2025-04-19', 'Rosado de Navarra x3', 'rosado', '31.90', 'Alcobendas', 'si'),
('WEB-10213', 'Noelia Molina Sánchez', 'NOELIA.MOLINA@EXAMPLE.NET', '(662) 962 611', '2024-02-27', 'Rosado Cigales x1', 'rosado', '14.90', 'Tres Cantos', 'si'),
('WEB-10155', 'Ainhoa Guerrero Castillo', 'Ainhoa.guerrero@example.com', '628358634', '2025-03-27', 'Fino de Jerez x12', 'generoso', '124.90', 'Tres Cantos', 'no'),
('WEB-10392', 'Elena Medina Navarro', 'Elena.medina@example.net', '672305482', '2026-01-22', 'Champagne brut x1', 'espumoso', '43.90', 'Pozuelo', 'si'),
('WEB-10416', 'Noelia  Ramos Marín', 'noelia.ramos@mail.example.net', '606659253', '2026-09-30', 'Fino de Jerez x1', 'generoso', '14.90', 'Alcobendas', 'si'),
('WEB-10205', 'RAQUEL GIL VÁZQUEZ', '  raquel.gil@example.com ', '631-957-107', '2024-08-25', 'Pedro Ximénez x6', 'generoso', '112.90', 'Las Rozas', 'si'),
('WEB-10578', 'Nuria Lozano Mendez', '  nuria.lozano@mail.example.net ', '614-030-888', '2025-05-09', 'Albariño x6', 'blanco', '88.90', 'Leganés', 'si'),
('WEB-10144', 'Diego  Ramos Guerrero', 'diego.ramos@example.org', '+34 682 447 848', '2024-12-17', 'Txakoli x3', 'blanco', '40.90', 'Getafe', 'no'),
('WEB-10474', 'Laura  García Gil', 'LAURA.GARCIA@CORREO.EXAMPLE.COM', '697-494-759', '2024-07-08', 'Verdejo Rueda x6', 'blanco', '58.90', 'Getafe', 'si'),
('WEB-10304', 'Íñigo  Sánchez Santos', 'Inigo.sanchez@example.org', '641634143', '2025-08-23', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Las Rozas', 'si'),
('WEB-10100', 'Mario Martínez Medina', 'mario.martinez@example.com', '663 24 85 19', '2024-04-16', 'Pedro Ximénez x1', 'generoso', '22.90', 'Majadahonda', 'si'),
('WEB-10245', 'JULIA VÁZQUEZ RUBIO', 'JULIA.VAZQUEZ@EXAMPLE.COM', '(698) 502 013', '2024-04-24', 'Champagne brut x2', 'espumoso', '82.90', 'Las Rozas', 'no'),
('WEB-10530', 'Nuria Domínguez Marín', 'NURIA.DOMINGUEZ@EXAMPLE.ORG', '+34 661 506 740', '2025-01-05', 'Rosado de Navarra x6', 'rosado', '58.90', 'Pozuelo', 'no'),
('WEB-10566', 'Adrián Domínguez Blanco', 'adrian.dominguez@correo.example.com', '643 16 19 43', '2024-08-17', 'Rosado Cigales x3', 'rosado', '34.90', 'Tres Cantos', 'si'),
('WEB-10072', 'ALBA LOZANO GARCÍA', '  alba.lozano@example.net ', '605 34 27 54', '2024-11-25', 'Bierzo mencía x3', 'tinto', '49.90', 'Getafe', 'si'),
('WEB-10375', 'paula guerrero blanco', 'paula.guerrero@mail.example.net', '(668) 679 678', '2026-08-30', 'Godello x1', 'blanco', '21.90', 'Getafe', 'si'),
('WEB-10431', 'Javier  Santos Cano', 'javier.santos@example.com', '+34 679 967 775', '2024-02-27', 'Verdejo Rueda x2', 'blanco', '22.90', 'Pozuelo', 'no'),
('WEB-10002', 'begoña iglesias castillo', 'BEGONA.IGLESIAS@EXAMPLE.NET', '653676275', '2024-08-05', 'Rosado Cigales x6', 'rosado', '64.90', 'Majadahonda', 'no'),
('WEB-10131', 'Ramón Medina Díaz', 'RAMON.MEDINA@CORREO.EXAMPLE.COM', '663 66 63 07', '2026-09-12', 'Rosado de Navarra x6', 'rosado', '58.90', 'Tres Cantos', 'si'),
('WEB-10305', 'Ainhoa Lopez Castillo', '  ainhoa.lopez@example.org ', '+34 668 829 745', '2025-02-15', 'Pedro Ximénez x2', 'generoso', '40.90', 'Madrid', 'si'),
('WEB-10261', 'Sergio  Gil Sanz', 'sergio.gil@example.com', '614 57 58 16', '2025-04-04', 'Priorat joven x2', 'tinto', '42.90', 'Alcobendas', 'si'),
('WEB-10619', 'Andrés Blanco Muñoz', 'andres.blanco@correo.example.com', '+34 635 234 339', '2025-10-06', 'Ribera crianza x2', 'tinto', '36.90', 'Madrid', 'no'),
('WEB-10520', 'Noelia Torres Álvarez', 'noelia.torres@example.org', '608936471', '2024-10-01', 'Fino de Jerez x3', 'generoso', '34.90', 'Las Rozas', 'si'),
('WEB-10183', 'Ivan Dominguez Marin', 'ivan.dominguez@mail.example.net', '+34 649 413 321', '2026-06-14', 'Champagne brut x2', 'espumoso', '82.90', 'Alcobendas', 'no'),
('WEB-10251', 'Raquel Serrano Vazquez', 'raquel82@correo.example.com', '611438949', '2024-11-21', 'Verdejo Rueda x2', 'blanco', '22.90', 'Getafe', 'si'),
('WEB-10291', 'Raquel Vázquez Gil', 'raquel.vazquez@example.org', '608 83 97 53', '2024-01-24', 'Rosado de Navarra x2', 'rosado', '22.90', 'Las Rozas', 'no'),
('WEB-10196', 'Hugo Santos Moreno', '', '642 43 47 31', '2026-10-12', 'Champagne brut x6', 'espumoso', '238.90', 'Pozuelo', 'no'),
('WEB-10401', 'JOSÉ BLANCO GÓMEZ', 'jose.blanco@example.net', '648 12 63 97', '2026-10-28', 'Cava brut nature x3', 'espumoso', '37.90', 'Alcobendas', 'si'),
('WEB-10095', 'Sofía  Méndez Castro', 'sofia.mendez@mail.example.net', '+34 619 755 367', '2025-05-25', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Getafe', 'si'),
('WEB-10534', 'PABLO RUBIO SANZ', 'PABLO.RUBIO@EXAMPLE.NET', '673 13 89 11', '2024-12-13', 'Ribera crianza x6', 'tinto', '100.90', 'Leganés', 'no'),
('WEB-10499', 'Óscar  Marín Ortiz', 'OSCAR.MARIN@EXAMPLE.ORG', '624078220', '2025-08-24', 'Rosado de Navarra x3', 'rosado', '31.90', 'Madrid', 'si'),
('WEB-10562', 'josé fernández vázquez', '  jose96@correo.example.com ', '+34 616 323 836', '2024-12-28', 'Rosado Cigales x1', 'rosado', '14.90', 'Las Rozas', 'si'),
('WEB-10021', 'Alba Moreno Gomez', 'ALBA.MORENO@MAIL.EXAMPLE.NET', '656 62 02 09', '2024-02-04', 'Albariño x2', 'blanco', '32.90', 'Tres Cantos', 'si'),
('WEB-10503', 'sergio núñez ruiz', 'Sergio.nunez@example.org', '0034646161192', '2024-03-27', 'Toro roble x2', 'tinto', '30.90', 'Madrid', 'si'),
('WEB-10610', 'Andres Perez Garrido', 'Andres.perez@example.net', '+34 602 639 534', '2026-05-07', 'Ribera crianza x3', 'tinto', '52.90', 'Majadahonda', 'si'),
('WEB-10477', 'LAURA GARCÍA GIL', 'laura.garcia@correo.example.com', '697494759', '2025-07-04', 'Godello x1', 'blanco', '21.90', 'Getafe', 'si'),
('WEB-10162', 'Sofía López Guerrero', 'sofia.lopez@mail.example.net', '+34 669 703 765', '2026-07-23', 'Rosado Cigales x3', 'rosado', '34.90', 'Majadahonda', 'si'),
('WEB-10226', 'Pablo Ruiz Fernández', 'PABLO.RUIZ@CORREO.EXAMPLE.COM', '653 29 56 35', '2026-10-26', 'Toro roble x2', 'tinto', '30.90', 'Alcobendas', 'si'),
('WEB-10353', 'Ruben Martinez Ortiz', 'ruben.martinez@correo.example.com', '648 56 54 95', '2025-01-05', 'Amontillado x1', 'generoso', '25.90', 'Las Rozas', 'no'),
('WEB-10398', 'Claudia Sánchez Cano', 'Claudia.sanchez@mail.example.net', '+34 601 771 545', '2024-09-02', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Tres Cantos', 'no'),
('WEB-10453', 'Marta Romero Medina', 'marta.romero@example.org', '626-543-379', '2026-10-18', 'Bierzo mencía x3', 'tinto', '49.90', 'Madrid', 'si'),
('WEB-10152', 'Ainhoa Guerrero Castillo', 'AINHOA.GUERRERO@EXAMPLE.COM', '628 35 86 34', '2024-07-29', 'Fino de Jerez x1', 'generoso', '14.90', 'Tres Cantos', 'no'),
('WEB-10561', 'José Fernández Vázquez', '  jose96@correo.example.com ', '616 32 38 36', '2024-04-07', 'Rosado Cigales x3', 'rosado', '34.90', 'Las Rozas', 'si'),
('WEB-10481', 'Laura García Gil', '  laura.garcia@correo.example.com ', '(697) 494 759', '2026-07-15', 'Cava brut nature x6', 'espumoso', '70.90', 'Getafe', 'si'),
('WEB-10028', 'Noelia Fernández Navarro', 'Noelia.fernandez@correo.example.com', '(653) 127 928', '2024-12-23', 'Cava brut nature x3', 'espumoso', '37.90', 'Pozuelo', 'si'),
('WEB-10151', 'ainhoa guerrero castillo', 'ainhoa.guerrero@example.com', '(628) 358 634', '2024-06-01', 'Fino de Jerez x3', 'generoso', '34.90', 'Tres Cantos', 'no'),
('WEB-10123', 'VÍCTOR LOZANO CASTRO', 'victor.lozano@example.org', '(691) 888 689', '2026-02-21', 'Verdejo Rueda x1', 'blanco', '13.90', 'Tres Cantos', 'si'),
('WEB-10075', 'Ramón Romero Ruiz', 'ramon.romero@example.net', '+34 631 082 836', '2024-04-14', 'Rosado Cigales x3', 'rosado', '34.90', 'Getafe', 'no'),
('WEB-10034', 'Lucia Munoz Rubio', 'lucia.munoz@mail.example.net', '603629934', '2025-09-13', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Alcobendas', 'si'),
('WEB-10579', 'Adrián Marín Sanz', 'adrian.marin@mail.example.net', '(624) 659 483', '2024-09-30', 'Pedro Ximénez x6', 'generoso', '112.90', 'Alcobendas', 'si'),
('WEB-10235', 'julia marín lozano', '  julia.marin@example.org ', '0034689799898', '2026-09-27', 'Txakoli x2', 'blanco', '28.90', 'Majadahonda', 'si'),
('WEB-10242', 'Maria Cortes Ortiz', 'MARIA.CORTES@EXAMPLE.NET', '+34 698 787 826', '2024-09-14', 'Bierzo mencía x1', 'tinto', '19.90', 'Pozuelo', 'si'),
('WEB-10606', 'Ramón Blanco Prieto', 'Ramon.blanco@example.com', '636080433', '2025-04-11', 'Amontillado x1', 'generoso', '25.90', 'Pozuelo', 'no'),
('WEB-10553', 'VÍCTOR MUÑOZ RUBIO', 'victor.munoz@correo.example.com', '644-739-821', '2026-03-05', 'Rosado Cigales x6', 'rosado', '64.90', 'Pozuelo', 'si'),
('WEB-10308', 'Álvaro Domínguez Pérez', 'Alvaro.dominguez@example.org', '640186340', '2024-02-24', 'Amontillado x1', 'generoso', '25.90', 'Alcobendas', 'si'),
('WEB-10602', 'Diego  Domínguez Ramos', 'diego.dominguez@correo.example.com', '646-496-479', '2025-03-26', 'Amontillado x1', 'generoso', '25.90', 'Majadahonda', 'no'),
('WEB-10377', 'Alba Cano Díaz', 'Alba.cano@correo.example.com', '(643) 721 818', '2026-04-17', 'Priorat joven x6', 'tinto', '118.90', 'Getafe', 'si'),
('WEB-10163', 'sofía medina marín', 'sofia.medina@correo.example.com', '688-319-996', '2024-04-29', 'Toro roble x6', 'tinto', '82.90', 'Alcobendas', 'si'),
('WEB-10294', 'raquel vázquez gil', 'Raquel.vazquez@example.org', '+34 608 839 753', '2025-07-25', 'Rosado de Navarra x3', 'rosado', '31.90', 'Las Rozas', 'no'),
('WEB-10042', 'Irene Munoz Santos', '  irene.munoz@correo.example.com ', '+34 633 906 977', '2026-03-11', 'Rosado de Navarra x12', 'rosado', '112.90', 'Tres Cantos', 'si'),
('WEB-10509', 'Ramón  Díaz Ortiz', 'ramon.diaz@example.org', '0034609184558', '2025-03-01', 'Champagne brut x3', 'espumoso', '121.90', 'Madrid', 'no'),
('WEB-10124', 'Víctor Lozano Castro', 'VICTOR.LOZANO@EXAMPLE.ORG', '691 88 86 89', '2026-07-09', 'Albariño x2', 'blanco', '32.90', 'Tres Cantos', 'si'),
('WEB-10107', 'Marta Muñoz López', 'MARTA.MUNOZ@EXAMPLE.ORG', '0034681424783', '2025-03-21', 'Champagne brut x6', 'espumoso', '238.90', 'Leganés', 'si'),
('WEB-10237', 'Irene Guerrero Gil', 'irene.guerrero@correo.example.com', '686 60 35 35', '2024-03-16', 'Cava brut nature x1', 'espumoso', '15.90', 'Tres Cantos', 'si'),
('WEB-10231', 'AINHOA ROMERO GUERRERO', 'ainhoa.romero@example.org', '614547000', '2025-08-30', 'Ribera crianza x3', 'tinto', '52.90', 'Majadahonda', 'si'),
('WEB-10288', 'andrés medina pérez', 'ANDRES.MEDINA@MAIL.EXAMPLE.NET', '(689) 920 225', '2024-01-17', 'Cava brut nature x1', 'espumoso', '15.90', 'Majadahonda', 'si'),
('WEB-10347', 'Daniel Santos Garrido', 'DANIEL.SANTOS@EXAMPLE.COM', '652-870-936', '2026-01-05', 'Corpinnat reserva x6', 'espumoso', '148.90', 'Madrid', 'no'),
('WEB-10080', 'rocío gil santos', 'rocio.gil@example.com', '681 20 73 27', '2024-07-01', 'Rioja reserva x6', 'tinto', '136.90', 'Pozuelo', 'si'),
('WEB-10448', 'María Cano Castillo', 'maria.cano@example.org', '+34 690 617 063', '2024-11-23', 'Cava brut nature x3', 'espumoso', '37.90', 'Alcobendas', 'si'),
('WEB-10430', 'Andres Lopez Dominguez', 'andres.lopez@example.com', '+34 676 687 657', '2026-01-02', 'Rosado Cigales x3', 'rosado', '34.90', 'Las Rozas', 'no'),
('WEB-10054', 'Iván  Prieto Serrano', '  ivan.prieto@example.org ', '(696) 921 659', '2024-10-16', 'Amontillado x2', 'generoso', '46.90', 'Leganés', 'si'),
('WEB-10508', 'RAMÓN DÍAZ ORTIZ', '  ramon.diaz@example.org ', '609 18 45 58', '2024-04-27', 'Godello x3', 'blanco', '55.90', 'Madrid', 'no'),
('WEB-10348', 'DANIEL SANTOS GARRIDO', 'daniel.santos@example.com', '+34 652 870 936', '2026-05-18', 'Cava brut nature x12', 'espumoso', '136.90', 'Madrid', 'no'),
('WEB-10216', 'begoña ruiz castro', 'begona.ruiz@mail.example.net', '650629793', '2025-02-03', 'Ribera crianza x1', 'tinto', '20.90', 'Alcobendas', 'no'),
('WEB-10262', 'Sergio Gil Sanz', 'SERGIO.GIL@EXAMPLE.COM', '614 57 58 16', '2026-02-01', 'Toro roble x3', 'tinto', '43.90', 'Alcobendas', 'si'),
('WEB-10359', 'Laura  Blanco Gómez', 'Laura.blanco@mail.example.net', '637 86 83 31', '2024-08-25', 'Champagne brut x1', 'espumoso', '43.90', 'Getafe', 'si'),
('WEB-10432', 'Javier Santos Cano', '  javier.santos@example.com ', '(679) 967 775', '2026-06-24', 'Godello x6', 'blanco', '106.90', 'Pozuelo', 'no'),
('WEB-10378', 'daniel marín ruiz', 'DANIEL.MARIN@MAIL.EXAMPLE.NET', '676 38 93 07', '2024-03-08', 'Rosado Cigales x1', 'rosado', '14.90', 'Pozuelo', 'si'),
('WEB-10444', 'SOFÍA SANTOS GUERRERO', 'SOFIA.SANTOS@EXAMPLE.ORG', '0034668001493', '2024-02-27', 'Rosado Cigales x6', 'rosado', '64.90', 'Las Rozas', 'si'),
('WEB-10466', 'Raquel Vázquez Prieto', 'raquel.vazquez@mail.example.net', '(615) 521 095', '2025-10-25', 'Fino de Jerez x1', 'generoso', '14.90', 'Pozuelo', 'si'),
('WEB-10516', 'Jorge  Santos García', 'JORGE.SANTOS@CORREO.EXAMPLE.COM', '647 78 63 15', '2024-06-17', 'Rioja reserva x2', 'tinto', '48.90', 'Las Rozas', 'si'),
('WEB-10554', 'Víctor Muñoz Rubio', 'victor.munoz@correo.example.com', '+34 644 739 821', '2026-06-09', 'Rosado Cigales x1', 'rosado', '14.90', 'Pozuelo', 'si'),
('WEB-10164', 'Sofía  Medina Marín', 'Sofia.medina@correo.example.com', '(688) 319 996', '2024-06-27', 'Champagne brut x12', 'espumoso', '472.90', 'Alcobendas', 'si'),
('WEB-10408', 'Diego Cortes Sanchez', 'diego.cortes@example.net', '626 20 67 88', '2024-07-29', 'Champagne brut x1', 'espumoso', '43.90', 'Getafe', 'si'),
('WEB-10571', 'Adrian Alvarez Blanco', 'Adrian.alvarez@correo.example.com', '624-234-273', '2026-10-04', 'Cava brut nature x1', 'espumoso', '15.90', 'Tres Cantos', 'no'),
('WEB-10570', 'Adrián Álvarez Blanco', 'adrian.alvarez@correo.example.com', '624234273', '2025-07-02', 'Corpinnat reserva x6', 'espumoso', '148.90', 'Tres Cantos', 'no'),
('WEB-10005', 'ALBA SÁNCHEZ BLANCO', 'alba.sanchez@correo.example.com', '666-912-491', '2026-10-31', 'Rosado de Navarra x3', 'rosado', '31.90', 'Alcobendas', 'si'),
('WEB-10531', 'Nuria  Domínguez Marín', 'nuria.dominguez@example.org', '661-506-740', '2025-03-21', 'Pedro Ximénez x6', 'generoso', '112.90', 'Pozuelo', 'no'),
('WEB-10389', 'Claudia Romero Ortiz', '  claudia.romero@mail.example.net ', '686-142-966', '2024-06-06', 'Rosado de Navarra x2', 'rosado', '22.90', 'Pozuelo', 'no'),
('WEB-10313', 'Adrián Ortiz Medina', 'Adrian.ortiz@example.org', '664-298-966', '2025-08-02', 'Bierzo mencía x3', 'tinto', '49.90', 'Tres Cantos', 'no'),
('WEB-10270', 'raquel guerrero moreno', 'raquel.guerrero@example.net', '0034694254194', '2025-05-03', 'Rosado de Navarra x2', 'rosado', '22.90', 'Majadahonda', 'si'),
('WEB-10280', 'Adrián Fernández Serrano', 'adrian.fernandez@example.net', '691-017-928', '2025-04-15', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Tres Cantos', 'si'),
('WEB-10441', 'Marta  Molina Moreno', 'marta.molina@example.net', '(668) 175 464', '2025-12-20', 'Priorat joven x1', 'tinto', '23.90', 'Tres Cantos', 'si'),
('WEB-10465', 'Raquel Vázquez Prieto', 'Raquel.vazquez@mail.example.net', '615-521-095', '2025-06-12', 'Corpinnat reserva x2', 'espumoso', '52.90', 'Pozuelo', 'si'),
('WEB-10206', 'Raquel Gil Vázquez', 'RAQUEL86@EXAMPLE.NET', '0034631957107', '2026-02-11', 'Amontillado x3', 'generoso', '67.90', 'Las Rozas', 'si'),
('WEB-10425', 'ADRIÁN RAMOS GÓMEZ', '  adrian.ramos@correo.example.com ', '624 32 82 20', '2025-05-15', 'Rioja reserva x1', 'tinto', '26.90', 'Las Rozas', 'no'),
('WEB-10013', 'Jorge Ramos Castro', 'jorge.ramos@example.net', '680372422', '2024-05-27', 'Fino de Jerez x2', 'generoso', '24.90', 'Leganés', 'si'),
('WEB-10112', 'Noelia Alvarez Mendez', 'Noelia.alvarez@mail.example.net', '0034629976558', '2024-01-22', 'Bierzo mencía x3', 'tinto', '49.90', 'Las Rozas', 'no'),
('WEB-10491', 'Julia Pérez Fernández', 'Julia.perez@mail.example.net', '634 34 13 42', '2025-08-10', 'Rosado de Navarra x2', 'rosado', '22.90', 'Tres Cantos', 'no'),
('WEB-10455', 'tomás gómez ruiz', 'Tomas.gomez@mail.example.net', '+34 637 356 490', '2025-10-25', 'Albariño x1', 'blanco', '18.90', 'Getafe', 'si'),
('WEB-10373', 'paula guerrero blanco', 'PAULA.GUERRERO@', '668 67 96 78', '2026-02-05', 'Albariño x3', 'blanco', '46.90', 'Getafe', 'si'),
('WEB-10490', 'Julia Perez Fernandez', 'julia.perez@mail.example.net', '634-341-342', '2025-05-19', 'Rosado Cigales x1', 'rosado', '14.90', 'Tres Cantos', 'no'),
('WEB-10568', 'adrián álvarez blanco', '  adrian.alvarez@correo.example.com ', '624 23 42 73', '2025-06-28', 'Champagne brut x6', 'espumoso', '238.90', 'Tres Cantos', 'no'),
('WEB-10073', 'Alba Lozano García', 'Alba.lozano@example.net', '605-342-754', '2025-07-04', 'Pedro Ximénez x1', 'generoso', '22.90', 'Getafe', 'si'),
('WEB-10459', 'ELENA IGLESIAS ÁLVAREZ', 'ELENA.IGLESIAS@EXAMPLE.NET', '610 24 92 00', '2024-11-14', 'Rosado de Navarra x12', 'rosado', '112.90', 'Leganés', 'si'),
('WEB-10538', 'Pablo Vázquez Navarro', '  pablo.vazquez@correo.example.com ', '625513978', '2024-12-15', 'Rosado Cigales x6', 'rosado', '64.90', 'Leganés', 'si'),
('WEB-10483', 'mario cortés santos', 'MARIO.CORTES@MAIL.EXAMPLE.NET', '682-409-005', '2026-06-18', 'Champagne brut x6', 'espumoso', '238.90', 'Pozuelo', 'no'),
('WEB-10475', 'Laura  García Gil', '  laura.garcia@correo.example.com ', '(697) 494 759', '2024-11-21', 'Champagne brut x6', 'espumoso', '238.90', 'Getafe', 'si'),
('WEB-10173', 'JORGE CALVO MÉNDEZ', 'jorge.calvo@mail.example.net', '616-700-972', '2026-11-02', 'Fino de Jerez x2', 'generoso', '24.90', 'Pozuelo', 'si'),
('WEB-10599', 'Claudia López Pérez', 'javier.santos@example.com', '0034671508716', '2024-06-30', 'Pedro Ximénez x1', 'generoso', '22.90', 'Pozuelo', 'si'),
('WEB-10504', 'Sergio Núñez Ruiz', 'sergio.nunez@example.org', '646-161-192', '2026-08-18', 'Godello x6', 'blanco', '106.90', 'Madrid', 'si'),
('WEB-10284', 'nuria ramos medina', 'Nuria.ramos@example.org', '687030164', '2024-12-27', 'Fino de Jerez x2', 'generoso', '24.90', 'Las Rozas', 'si'),
('WEB-10575', 'Lucía Castro Ortiz', 'lucia.castro@correo.example.com', '630212518', '2025-03-13', 'Champagne brut x1', 'espumoso', '43.90', 'Leganés', 'no'),
('WEB-10495', 'Pablo  Calvo Núñez', '  pablo.calvo@mail.example.net ', '(621) 554 968', '2024-11-08', 'Amontillado x6', 'generoso', '130.90', 'Leganés', 'si'),
('WEB-10199', 'Nuria Álvarez Prieto', 'nuria.alvarez@example.org', '+34 649 045 478', '2024-01-24', 'Toro roble x2', 'tinto', '30.90', 'Alcobendas', 'si'),
('WEB-10451', 'Marta  Romero Medina', '', '(626) 543 379', '2025-05-06', 'Rosado Cigales x3', 'rosado', '34.90', 'Madrid', 'si'),
('WEB-10179', 'Daniel Ramos Guerrero', 'daniel.ramos@example.com', '(620) 389 928', '2025-03-24', 'Txakoli x2', 'blanco', '28.90', 'Madrid', 'si'),
('WEB-10120', 'Noelia Álvarez Méndez', 'noelia.alvarez@mail.example.net', '629976558', '2026-11-01', 'Toro roble x6', 'tinto', '82.90', 'Las Rozas', 'no'),
('WEB-10275', 'Jorge Garrido Méndez', 'JORGE.GARRIDO@MAIL.EXAMPLE.NET', '0034694343590', '2025-09-30', 'Rosado de Navarra x2', 'rosado', '22.90', 'Las Rozas', 'si'),
('WEB-10496', 'Pablo Calvo Núñez', 'PABLO.CALVO@MAIL.EXAMPLE.NET', '621554968', '2025-10-04', 'Amontillado x1', 'generoso', '25.90', 'Leganés', 'si'),
('WEB-10337', 'SERGIO SÁNCHEZ MUÑOZ', 'Sergio.sanchez@correo.example.com', '0034607962531', '2026-09-20', 'Fino de Jerez x6', 'generoso', '64.90', 'Las Rozas', 'si'),
('WEB-10255', 'raquel serrano vázquez', 'Raquel.serrano@correo.example.com', '(611) 438 949', '2026-11-18', 'Cava brut nature x1', 'espumoso', '15.90', 'Getafe', 'si'),
('WEB-10019', 'Diego Romero Calvo', 'DIEGO.ROMERO@CORREO.EXAMPLE.COM', '0034643113461', '2025-12-09', 'Rosado Cigales x2', 'rosado', '24.90', 'Madrid', 'si'),
('WEB-10258', 'Marta Torres Castro', 'Marta.torres@example.com', '645-640-180', '2024-01-15', 'Champagne brut x1', 'espumoso', '43.90', 'Tres Cantos', 'si'),
('WEB-10154', 'Ainhoa  Guerrero Castillo', 'ainhoa.guerrero@example.com', '628358634', '2024-08-31', 'Godello x6', 'blanco', '106.90', 'Tres Cantos', 'no'),
('WEB-10136', 'Víctor  Pérez Pérez', 'VICTOR.PEREZ@MAIL.EXAMPLE.NET', '0034658073039', '2024-05-26', 'Fino de Jerez x1', 'generoso', '14.90', 'Madrid', 'si'),
('WEB-10068', 'Laura  Moreno Garrido', 'Laura.moreno@example.org', '618-407-684', '2026-10-15', 'Rosado de Navarra x3', 'rosado', '31.90', 'Majadahonda', 'si'),
('WEB-10396', 'Julia Moreno Lozano', 'JULIA.MORENO@EXAMPLE.NET', '(647) 535 031', '2024-06-25', 'Amontillado x2', 'generoso', '46.90', 'Leganés', 'no'),
('WEB-10340', 'HUGO CASTILLO GIL', '  hugo.castillo@mail.example.net ', '641784732', '2025-04-12', 'Txakoli x3', 'blanco', '40.90', 'Las Rozas', 'si'),
('WEB-10372', 'Paula Guerrero Blanco', '  paula.guerrero@mail.example.net ', '(668) 679 678', '2025-11-19', 'Verdejo Rueda x3', 'blanco', '31.90', 'Getafe', 'si'),
('WEB-10489', 'Julia Pérez Fernández', '  julia.perez@mail.example.net ', '(634) 341 342', '2025-04-19', 'Rosado Cigales x2', 'rosado', '24.90', 'Tres Cantos', 'no'),
('WEB-10393', 'ELENA MEDINA NAVARRO', 'ELENA.MEDINA@EXAMPLE.NET', '+34 672 305 482', '2026-08-10', 'Corpinnat reserva x2', 'espumoso', '52.90', 'Pozuelo', 'si'),
('WEB-10193', 'hugo santos moreno', 'Hugo.santos@correo.example.com', '642 43 47 31', '2026-03-31', 'Rosado Cigales x6', 'rosado', '64.90', 'Pozuelo', 'no'),
('WEB-10539', 'Pablo Vázquez Navarro', '  pablo.vazquez@correo.example.com ', '625-513-978', '2025-02-28', 'Amontillado x6', 'generoso', '130.90', 'Leganés', 'si'),
('WEB-10026', 'Alba Moreno Gómez', '  alba.moreno@mail.example.net ', '656-620-209', '2026-09-25', 'Pedro Ximénez x3', 'generoso', '58.90', 'Tres Cantos', 'si'),
('WEB-10292', 'raquel vázquez gil', '', '608 83 97 53', '2024-04-04', 'Toro roble x3', 'tinto', '43.90', 'Las Rozas', 'no'),
('WEB-10524', 'Inés Iglesias Muñoz', 'ines.iglesias@example.net', '+34 684 916 872', '2024-07-18', 'Rosado de Navarra x2', 'rosado', '22.90', 'Tres Cantos', 'no'),
('WEB-10324', 'Adrián Rubio Fernández', 'adrian.rubio@example.net', '0034605460397', '2025-04-12', 'Champagne brut x1', 'espumoso', '43.90', 'Getafe', 'no'),
('WEB-10225', 'Pablo Ruiz Fernández', 'PABLO.RUIZ@CORREO.EXAMPLE.COM', '0034653295635', '2025-07-24', 'Fino de Jerez x1', 'generoso', '14.90', 'Alcobendas', 'si'),
('WEB-10388', 'Paula Guerrero Álvarez', 'PAULA.GUERRERO@EXAMPLE.COM', '693-677-707', '2024-03-23', 'Ribera crianza x6', 'tinto', '100.90', 'Tres Cantos', 'si'),
('WEB-10201', 'Nuria Álvarez Prieto', 'nuria.alvarez@example.org', '0034649045478', '2024-10-31', 'Bierzo mencía x6', 'tinto', '94.90', 'Alcobendas', 'si'),
('WEB-10321', 'MARTÍN DÍAZ MÉNDEZ', 'martin.diaz@mail.example.net', '(628) 331 801', '2024-12-20', 'Rioja reserva x3', 'tinto', '70.90', 'Pozuelo', 'si'),
('WEB-10593', 'ADRIÁN MÉNDEZ CALVO', 'adrian.mendez@example.org', '+34 665 638 109', '2025-03-06', 'Verdejo Rueda x6', 'blanco', '58.90', 'Getafe', 'si'),
('WEB-10527', 'Irene Dominguez Ruiz', 'irene.dominguez@correo.example.com', '+34 652 478 809', '2025-04-23', 'Cava brut nature x1', 'espumoso', '15.90', 'Leganés', 'no'),
('WEB-10224', 'Pablo Ruiz Fernández', 'Pablo.ruiz@correo.example.com', '653 29 56 35', '2025-01-07', 'Fino de Jerez x2', 'generoso', '24.90', 'Alcobendas', 'si'),
('WEB-10461', 'Elena Iglesias Álvarez', 'Elena.iglesias@example.net', '610 24 92 00', '2025-05-21', 'Albariño x6', 'blanco', '88.90', 'Leganés', 'si'),
('WEB-10417', 'adrián díaz navarro', 'Adrian.diaz@example.net', '0034626417092', '2024-10-02', 'Bierzo mencía x2', 'tinto', '34.90', 'Getafe', 'no'),
('WEB-10338', 'Hugo Castillo Gil', 'Hugo.castillo@mail.example.net', '0034641784732', '2024-10-14', 'Txakoli x6', 'blanco', '76.90', 'Las Rozas', 'si'),
('WEB-10529', 'Irene Domínguez Ruiz', 'irene.dominguez@correo.example.com', '652478809', '2025-10-23', 'Cava brut nature x2', 'espumoso', '26.90', 'Leganés', 'no'),
('WEB-10510', 'Ramón Díaz Ortiz', 'Ramon.diaz@example.org', '609-184-558', '2025-04-16', 'Rosado de Navarra x3', 'rosado', '31.90', 'Madrid', 'no'),
('WEB-10551', 'Víctor  Muñoz Rubio', 'victor.munoz@correo.example.com', '+34 644 739 821', '2025-01-13', 'Rosado de Navarra x6', 'rosado', '58.90', 'Pozuelo', 'si');
insert into source_online_orders (order_id, customer_name, email, phone, ordered_at, product, wine_style, amount_eur, shipping_city, newsletter_optin) values
('WEB-10574', 'Adrián Castro Díaz', 'Adrian.castro@mail.example.net', '+34 659 866 840', '2026-06-08', 'Toro roble x1', 'tinto', '17.90', 'Madrid', 'si'),
('WEB-10290', 'Andrés  Medina Pérez', 'andres.medina@mail.example.net', '689 92 02 25', '2025-12-31', 'Cava brut nature x6', 'espumoso', '70.90', 'Majadahonda', 'si'),
('WEB-10165', 'Sofía Medina Marín', 'sofia.medina@correo.example.com', '688 31 99 96', '2024-07-02', 'Rioja reserva x12', 'tinto', '268.90', 'Alcobendas', 'si'),
('WEB-10614', 'Martin Lozano Munoz', 'martin.lozano@example.com', '(685) 374 587', '2025-10-23', 'Rosado de Navarra x1', 'rosado', '13.90', 'Madrid', 'si'),
('WEB-10573', 'Sergio Prieto Castillo', 'sergio.prieto@', '0034677616054', '2025-02-16', 'Champagne brut x2', 'espumoso', '82.90', 'Leganés', 'si'),
('WEB-10166', 'Sofía  Medina Marín', 'sofia.medina@correo.example.com', '0034688319996', '2024-07-20', 'Bierzo mencía x3', 'tinto', '49.90', 'Alcobendas', 'si'),
('WEB-10169', 'Jorge Guerrero Ortiz', 'Jorge.guerrero@example.net', '613 39 34 04', '2026-11-08', 'Verdejo Rueda x1', 'blanco', '13.90', 'Tres Cantos', 'si'),
('WEB-10547', 'Sergio  Ortiz Vázquez', '  sergio.ortiz@mail.example.net ', '0034637411628', '2025-01-04', 'Rosado de Navarra x6', 'rosado', '58.90', 'Pozuelo', 'si'),
('WEB-10257', 'carmen castro muñoz', 'Carmen.castro@example.net', '622-578-787', '2026-09-03', 'Cava brut nature x6', 'espumoso', '70.90', 'Majadahonda', 'no'),
('WEB-10115', 'Noelia Alvarez Mendez', '  noelia.alvarez@mail.example.net ', '629976558', '2024-07-16', 'Toro roble x6', 'tinto', '82.90', 'Las Rozas', 'no'),
('WEB-10010', 'Begoña Prieto Guerrero', 'Begona.prieto@example.net', '631-147-624', '2024-01-11', 'Albariño x1', 'blanco', '18.90', 'Tres Cantos', 'no'),
('WEB-10460', 'elena iglesias álvarez', 'Elena.iglesias@example.net', '610 24 92 00', '2025-01-28', 'Txakoli x2', 'blanco', '28.90', 'Leganés', 'si'),
('WEB-10253', 'Raquel Serrano Vazquez', 'RAQUEL.SERRANO@CORREO.EXAMPLE.COM', '611438949', '2025-07-05', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Getafe', 'si'),
('WEB-10454', 'Tomás  Gómez Ruiz', 'tomas.gomez@mail.example.net', '637 35 64 90', '2025-08-16', 'Cava brut nature x6', 'espumoso', '70.90', 'Getafe', 'si'),
('WEB-10133', 'José Díaz Calvo', '  jose.diaz@correo.example.com ', '(628) 903 498', '2026-06-03', 'Toro roble x6', 'tinto', '82.90', 'Leganés', 'si'),
('WEB-10445', 'Sofía Santos Guerrero', '  sofia.santos@example.org ', '668-001-493', '2024-03-06', 'Albariño x3', 'blanco', '46.90', 'Las Rozas', 'si'),
('WEB-10171', 'Jorge  Calvo Méndez', '  jorge96@example.com ', '+34 616 700 972', '2025-06-03', 'Fino de Jerez x3', 'generoso', '34.90', 'Pozuelo', 'si'),
('WEB-10110', 'Ramon Martinez Perez', '  ramon.martinez@correo.example.com ', '616 45 25 49', '2025-04-02', 'Rosado de Navarra x1', 'rosado', '13.90', 'Las Rozas', 'no'),
('WEB-10041', 'IRENE MUÑOZ SANTOS', 'irene.munoz@correo.example.com', '633-906-977', '2026-02-12', 'Rosado Cigales x3', 'rosado', '34.90', 'Tres Cantos', 'si'),
('WEB-10020', 'DIEGO ROMERO CALVO', 'Diego.romero@correo.example.com', '643113461', '2026-08-07', 'Toro roble x3', 'tinto', '43.90', 'Madrid', 'si'),
('WEB-10404', 'Claudia  Cano García', 'Claudia.cano@example.net', '630-122-180', '2026-06-28', 'Albariño x6', 'blanco', '88.90', 'Madrid', 'si'),
('WEB-10367', 'MARIO NÚÑEZ GIL', 'mario.nunez@mail.example.net', '643 30 28 49', '2026-06-29', 'Rosado de Navarra x2', 'rosado', '22.90', 'Las Rozas', 'si'),
('WEB-10160', 'Sofia Lopez Guerrero', 'sofia.lopez@mail.example.net', '669 70 37 65', '2025-08-07', 'Txakoli x12', 'blanco', '148.90', 'Majadahonda', 'si'),
('WEB-10282', 'Nuria Ramos Medina', 'nuria.ramos@example.org', '687030164', '2024-04-03', 'Amontillado x6', 'generoso', '130.90', 'Las Rozas', 'si'),
('WEB-10096', 'SOFÍA MÉNDEZ CASTRO', 'Sofia.mendez@mail.example.net', '619 75 53 67', '2026-09-24', 'Champagne brut x2', 'espumoso', '82.90', 'Getafe', 'si'),
('WEB-10061', 'LUCÍA SERRANO ROMERO', 'lucia.serrano@mail.example.net', '669538522', '2024-02-12', 'Cava brut nature x1', 'espumoso', '15.90', 'Las Rozas', 'no'),
('WEB-10190', 'Hugo  Santos Moreno', 'HUGO.SANTOS@CORREO.EXAMPLE.COM', '642-434-731', '2025-01-25', 'Cava brut nature x1', 'espumoso', '15.90', 'Pozuelo', 'no'),
('WEB-10149', 'Marta Domínguez Ramos', 'marta.dominguez@mail.example.net', '+34 657 144 111', '2025-09-02', 'Pedro Ximénez x6', 'generoso', '112.90', 'Alcobendas', 'no'),
('WEB-10168', 'Sofía Medina Marín', '  sofia.medina@correo.example.com ', '688-319-996', '2026-12-06', 'Champagne brut x12', 'espumoso', '472.90', 'Alcobendas', 'si'),
('WEB-10555', 'Víctor Muñoz Rubio', 'VICTOR.MUNOZ@CORREO.EXAMPLE.COM', '644739821', '2026-08-03', 'Pedro Ximénez x1', 'generoso', '22.90', 'Pozuelo', 'si'),
('WEB-10102', 'Mario Martinez Medina', '', '+34 663 248 519', '2026-01-14', 'Fino de Jerez x3', 'generoso', '34.90', 'Majadahonda', 'si'),
('WEB-10229', 'ainhoa romero guerrero', '  ainhoa.romero@example.org ', '(614) 547 000', '2025-01-17', 'Txakoli x3', 'blanco', '40.90', 'Majadahonda', 'si'),
('WEB-10612', 'Martin Lozano Munoz', 'Martin.lozano@example.com', '0034685374587', '2024-05-26', 'Priorat joven x2', 'tinto', '42.90', 'Madrid', 'si'),
('WEB-10295', 'Raquel Vázquez Gil', 'raquel.vazquez@example.org', '608-839-753', '2025-09-16', 'Rosado de Navarra x3', 'rosado', '31.90', 'Las Rozas', 'no'),
('WEB-10024', 'Alba Moreno Gomez', 'alba.moreno@mail.example.net', '0034656620209', '2025-06-23', 'Pedro Ximénez x2', 'generoso', '40.90', 'Tres Cantos', 'si'),
('WEB-10092', 'rubén santos guerrero', '  rocio.ramos@correo.example.com ', '+34 649 762 125', '2025-03-24', 'Bierzo mencía x6', 'tinto', '94.90', 'Leganés', 'no'),
('WEB-10519', 'Noelia  Torres Álvarez', 'Noelia.torres@example.org', '608 93 64 71', '2024-03-29', 'Fino de Jerez x6', 'generoso', '64.90', 'Las Rozas', 'si'),
('WEB-10550', 'JOSÉ SANZ CANO', 'jose.sanz@example.net', '(676) 926 969', '2024-07-19', 'Champagne brut x1', 'espumoso', '43.90', 'Alcobendas', 'no'),
('WEB-10407', 'diego cortés sánchez', 'diego.cortes@example.net', '(626) 206 788', '2024-06-09', 'Corpinnat reserva x2', 'espumoso', '52.90', 'Getafe', 'si'),
('WEB-10011', 'BEGOÑA PRIETO GUERRERO', 'BEGONA.PRIETO@EXAMPLE.NET', '(631) 147 624', '2024-08-25', 'Albariño x2', 'blanco', '32.90', 'Tres Cantos', 'no'),
('WEB-10178', 'daniel ramos guerrero', '  daniel.ramos@example.com ', '+34 620 389 928', '2024-02-15', 'Rioja reserva x1', 'tinto', '26.90', 'Madrid', 'si'),
('WEB-10033', 'Lucía Muñoz Rubio', '  lucia.munoz@mail.example.net ', '603 62 99 34', '2025-09-07', 'Corpinnat reserva x2', 'espumoso', '52.90', 'Alcobendas', 'si'),
('WEB-10287', 'Iván  López Sánchez', '  ivan91@example.net ', '635992658', '2024-11-13', 'Rosado Cigales x3', 'rosado', '34.90', 'Las Rozas', 'no'),
('WEB-10296', 'Raquel Vázquez Gil', 'RAQUEL.VAZQUEZ@EXAMPLE.ORG', '0034608839753', '2026-07-16', 'Bierzo mencía x1', 'tinto', '19.90', 'Las Rozas', 'no'),
('WEB-10604', 'MARÍA ÁLVAREZ GARCÍA', 'Maria.alvarez@example.com', '+34 665 799 607', '2026-01-08', 'Amontillado x2', 'generoso', '46.90', 'Majadahonda', 'si'),
('WEB-10202', 'nuria álvarez prieto', 'Nuria.alvarez@example.org', '+34 649 045 478', '2025-11-14', 'Cava brut nature x6', 'espumoso', '70.90', 'Alcobendas', 'si'),
('WEB-10003', 'BEGOÑA IGLESIAS CASTILLO', 'begona.iglesias@example.net', '+34 653 676 275', '2024-12-21', 'Corpinnat reserva x1', 'espumoso', '28.90', 'Majadahonda', 'no'),
('WEB-10173', 'JORGE CALVO MÉNDEZ', 'jorge.calvo@mail.example.net', '616-700-972', '2026-11-02', 'Fino de Jerez x2', 'generoso', '24.90', 'Pozuelo', 'si'),
('WEB-10374', 'Paula  Guerrero Blanco', 'paula.guerrero@mail.example.net', '(668) 679 678', '2026-07-20', 'Fino de Jerez x1', 'generoso', '14.90', 'Getafe', 'si'),
('WEB-10132', 'josé díaz calvo', 'Jose.diaz@correo.example.com', '0034628903498', '2025-02-03', 'Rioja reserva x3', 'tinto', '70.90', 'Leganés', 'si'),
('WEB-10215', 'María  Ramos Castillo', 'MARIA.RAMOS@EXAMPLE.NET', '625-980-681', '2025-08-18', 'Rosado Cigales x6', 'rosado', '64.90', 'Getafe', 'si'),
('WEB-10355', 'Adrián Gil Medina', '  adrian.gil@example.org ', '0034646694847', '2025-01-25', 'Pedro Ximénez x1', 'generoso', '22.90', 'Tres Cantos', 'si'),
('WEB-10365', 'mario núñez gil', 'Mario.nunez@mail.example.net', '643 30 28 49', '2025-11-15', 'Rosado de Navarra x6', 'rosado', '58.90', 'Las Rozas', 'si'),
('WEB-10412', 'Álvaro Garrido Calvo', '  alvaro.garrido@correo.example.com ', '0034661509056', '2026-08-18', 'Rosado Cigales x6', 'rosado', '64.90', 'Getafe', 'si'),
('WEB-10093', 'sofía méndez castro', 'Sofia.mendez@mail.example.net', '619755367', '2024-06-24', 'Corpinnat reserva x6', 'espumoso', '148.90', 'Getafe', 'si'),
('WEB-10472', 'Andres Serrano Alvarez', 'andres.serrano@example.org', '(697) 063 197', '2024-12-20', 'Toro roble x3', 'tinto', '43.90', 'Getafe', 'no'),
('WEB-10331', 'ADRIÁN RUBIO FERNÁNDEZ', 'Adrian.rubio@example.net', '(605) 460 397', '2026-08-29', 'Rosado de Navarra x6', 'rosado', '58.90', 'Getafe', 'no'),
('WEB-10217', 'begoña ruiz castro', '  begona.ruiz@mail.example.net ', '650-629-793', '2025-06-04', 'Ribera crianza x3', 'tinto', '52.90', 'Alcobendas', 'no'),
('WEB-10085', 'Rocío Gil Santos', 'Rocio.gil@example.com', '0034681207327', '2026-08-20', 'Bierzo mencía x1', 'tinto', '19.90', 'Pozuelo', 'si'),
('WEB-10406', 'DIEGO CORTÉS SÁNCHEZ', 'Diego.cortes@example.net', '0034626206788', '2024-03-15', 'Cava brut nature x3', 'espumoso', '37.90', 'Getafe', 'si'),
('WEB-10283', 'Nuria Ramos Medina', 'Nuria.ramos@example.org', '687 03 01 64', '2024-11-01', 'Fino de Jerez x3', 'generoso', '34.90', 'Las Rozas', 'si'),
('WEB-10252', 'Raquel Serrano Vázquez', '  raquel82@correo.example.com ', '+34 611 438 949', '2025-06-03', 'Champagne brut x6', 'espumoso', '238.90', 'Getafe', 'si'),
('WEB-10203', 'Álvaro Cano Navarro', '  alvaro.cano@mail.example.net ', '674692068', '2024-12-10', 'Rosado de Navarra x1', 'rosado', '13.90', 'Madrid', 'si'),
('WEB-10386', 'Rubén Gómez Sánchez', 'RUBEN.GOMEZ@EXAMPLE.ORG', '698-645-236', '2024-12-10', 'Godello x3', 'blanco', '55.90', 'Alcobendas', 'no'),
('WEB-10170', 'Jorge Calvo Méndez', '  jorge96@example.com ', '+34 616 700 972', '2024-01-17', 'Toro roble x2', 'tinto', '30.90', 'Pozuelo', 'si'),
('WEB-10613', 'Martín  Lozano Muñoz', 'Martin.lozano@example.com', '685374587', '2024-11-14', 'Rosado Cigales x3', 'rosado', '34.90', 'Madrid', 'si'),
('WEB-10368', 'Adrián Garrido Fernández', 'ADRIAN.GARRIDO@CORREO.EXAMPLE.COM', '695 37 31 59', '2025-04-07', 'Verdejo Rueda x2', 'blanco', '22.90', 'Getafe', 'no'),
('WEB-10419', 'Tomas Garrido Ruiz', 'TOMAS.GARRIDO@EXAMPLE.ORG', '628 26 73 06', '2024-04-10', 'Verdejo Rueda x6', 'blanco', '58.90', 'Madrid', 'si'),
('WEB-10379', 'Daniel Marín Ruiz', 'DANIEL.MARIN@MAIL.EXAMPLE.NET', '676-389-307', '2026-08-15', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Pozuelo', 'si'),
('WEB-10145', 'DIEGO RAMOS GUERRERO', '  diego.ramos@example.org ', '682447848', '2026-01-17', 'Rosado de Navarra x3', 'rosado', '31.90', 'Getafe', 'no'),
('WEB-10517', 'jorge santos garcía', 'JORGE.SANTOS@CORREO.EXAMPLE.COM', '0034647786315', '2024-07-22', 'Cava brut nature x6', 'espumoso', '70.90', 'Las Rozas', 'si'),
('WEB-10497', 'Pablo Calvo Nunez', 'pablo.calvo@mail.example.net', '621554968', '2026-01-26', 'Amontillado x2', 'generoso', '46.90', 'Leganés', 'si'),
('WEB-10314', 'laura lópez gómez', '  laura.lopez@correo.example.com ', '617643856', '2025-03-23', 'Rosado Cigales x3', 'rosado', '34.90', 'Alcobendas', 'si'),
('WEB-10185', 'Laura Molina Castillo', 'Laura.molina@example.com', '0034686718421', '2025-08-17', 'Champagne brut x2', 'espumoso', '82.90', 'Alcobendas', 'si'),
('WEB-10587', 'DANIEL ÁLVAREZ BLANCO', 'DANIEL.ALVAREZ@EXAMPLE.COM', '(634) 355 972', '2026-04-25', 'Priorat joven x12', 'tinto', '232.90', 'Las Rozas', 'no'),
('WEB-10581', 'Noelia Munoz Calvo', 'Noelia.munoz@example.com', '0034617194893', '2025-01-28', 'Amontillado x1', 'generoso', '25.90', 'Pozuelo', 'si'),
('WEB-10335', 'JAVIER GÓMEZ GARCÍA', 'javier.gomez@example.com', '0034621935392', '2026-07-01', 'Rosado de Navarra x1', 'rosado', '13.90', 'Majadahonda', 'si'),
('WEB-10018', 'diego romero calvo', 'DIEGO.ROMERO@CORREO.EXAMPLE.COM', '(643) 113 461', '2025-12-06', 'Rosado de Navarra x3', 'rosado', '31.90', 'Madrid', 'si'),
('WEB-10399', 'José Blanco Gómez', 'jose.blanco@example.net', '648126397', '2026-06-13', 'Godello x3', 'blanco', '55.90', 'Alcobendas', 'si'),
('WEB-10239', 'Irene Guerrero Gil', 'irene.guerrero@correo.example.com', '686 60 35 35', '2024-07-12', 'Verdejo Rueda x1', 'blanco', '13.90', 'Tres Cantos', 'si'),
('WEB-10008', 'María Molina Ortiz', 'Maria.molina@mail.example.net', '(677) 367 274', '2024-07-29', 'Pedro Ximénez x6', 'generoso', '112.90', 'Getafe', 'si'),
('WEB-10618', 'Pablo Vázquez Navarro', 'pablo85@example.org', '625513978', '2024-08-02', 'Rosado Cigales x6', 'rosado', '64.90', 'Leganés', 'si'),
('WEB-10410', 'Alvaro Garrido Calvo', 'Alvaro.garrido@correo.example.com', '661509056', '2025-09-07', 'Rioja reserva x3', 'tinto', '70.90', 'Getafe', 'si'),
('WEB-10047', 'Jorge Méndez Muñoz', 'jorge.mendez@correo.example.com', '+34 686 840 772', '2024-11-09', 'Txakoli x2', 'blanco', '28.90', 'Leganés', 'si'),
('WEB-10415', 'IRENE ÁLVAREZ PÉREZ', 'irene.alvarez@example.org', '0034636028367', '2025-10-31', 'Rosado de Navarra x1', 'rosado', '13.90', 'Majadahonda', 'si'),
('WEB-10588', 'Daniel Álvarez Blanco', 'daniel.alvarez@example.com', '0034634355972', '2026-06-14', 'Toro roble x1', 'tinto', '17.90', 'Las Rozas', 'no'),
('WEB-10302', 'Íñigo Sánchez Santos', 'inigo.sanchez@example.org', '+34 641 634 143', '2024-06-29', 'Albariño x2', 'blanco', '32.90', 'Las Rozas', 'si'),
('WEB-10050', 'JORGE MÉNDEZ MUÑOZ', 'Jorge.mendez@correo.example.com', '686-840-772', '2024-12-15', 'Verdejo Rueda x1', 'blanco', '13.90', 'Leganés', 'si'),
('WEB-10500', 'Óscar  Marín Ortiz', 'Oscar.marin@example.org', '624078220', '2026-04-06', 'Amontillado x1', 'generoso', '25.90', 'Madrid', 'si'),
('WEB-10361', 'Mario Núñez Gil', 'mario.nunez@mail.example.net', '643 30 28 49', '2024-11-17', 'Rosado de Navarra x3', 'rosado', '31.90', 'Las Rozas', 'si'),
('WEB-10114', 'NOELIA ÁLVAREZ MÉNDEZ', 'Noelia.alvarez@mail.example.net', '+34 629 976 558', '2024-06-15', 'Toro roble x3', 'tinto', '43.90', 'Las Rozas', 'no'),
('WEB-10091', 'Rubén Santos Guerrero', 'rocio.ramos@correo.example.com', '(649) 762 125', '2024-05-18', 'Amontillado x2', 'generoso', '46.90', 'Leganés', 'no'),
('WEB-10385', 'Rubén Gómez Sánchez', '  ruben.gomez@example.org ', '(698) 645 236', '2024-08-23', 'Verdejo Rueda x3', 'blanco', '31.90', 'Alcobendas', 'no'),
('WEB-10051', 'iván prieto serrano', 'IVAN.PRIETO@EXAMPLE.ORG', '0034696921659', '2024-01-09', 'Cava brut nature x3', 'espumoso', '37.90', 'Leganés', 'si'),
('WEB-10281', 'adrián fernández serrano', 'ADRIAN.FERNANDEZ@EXAMPLE.NET', '691017928', '2025-12-14', 'Cava brut nature x2', 'espumoso', '26.90', 'Tres Cantos', 'si'),
('WEB-10218', 'alba guerrero gil', 'ALBA.GUERRERO@EXAMPLE.COM', '(617) 160 503', '2024-05-06', 'Verdejo Rueda x1', 'blanco', '13.90', 'Alcobendas', 'si'),
('WEB-10052', 'Ivan Prieto Serrano', '  ivan.prieto@example.org ', '696 92 16 59', '2024-04-01', 'Albariño x3', 'blanco', '46.90', 'Leganés', 'si'),
('WEB-10552', 'Víctor Muñoz Rubio', '  victor.munoz@correo.example.com ', '(644) 739 821', '2025-03-31', 'Rosado Cigales x3', 'rosado', '34.90', 'Pozuelo', 'si'),
('WEB-10526', 'LAURA CASTILLO SÁNCHEZ', '', '622963298', '2024-01-26', 'Fino de Jerez x1', 'generoso', '14.90', 'Las Rozas', 'no'),
('WEB-10140', 'Inés Rubio Ramos', 'INES.RUBIO@MAIL.EXAMPLE.NET', '0034691388822', '2024-01-30', 'Albariño x6', 'blanco', '88.90', 'Madrid', 'no'),
('WEB-10241', 'ALBA VÁZQUEZ DOMÍNGUEZ', 'ALBA.VAZQUEZ@EXAMPLE.ORG', '617-398-700', '2026-05-10', 'Godello x6', 'blanco', '106.90', 'Tres Cantos', 'no'),
('WEB-10505', 'nuria ortiz garcía', 'nuria.ortiz@example.net', '(678) 661 713', '2024-05-10', 'Bierzo mencía x2', 'tinto', '34.90', 'Tres Cantos', 'si'),
('WEB-10121', 'VÍCTOR LOZANO CASTRO', 'victor.lozano@example.org', '691 88 86 89', '2024-08-15', 'Rosado Cigales x2', 'rosado', '24.90', 'Tres Cantos', 'si'),
('WEB-10066', 'Laura  Moreno Garrido', '  laura.moreno@example.org ', '(618) 407 684', '2024-06-26', 'Rosado Cigales x1', 'rosado', '14.90', 'Majadahonda', 'si'),
('WEB-10463', 'Raquel Vázquez Prieto', '  raquel.vazquez@mail.example.net ', '0034615521095', '2024-08-19', 'Cava brut nature x3', 'espumoso', '37.90', 'Pozuelo', 'si'),
('WEB-10309', 'ÁLVARO DOMÍNGUEZ PÉREZ', '  alvaro.dominguez@example.org ', '640-186-340', '2025-01-21', 'Fino de Jerez x3', 'generoso', '34.90', 'Alcobendas', 'si'),
('WEB-10022', 'Alba Moreno Gómez', 'alba.moreno@mail.example.net', '0034656620209', '2024-08-05', 'Pedro Ximénez x1', 'generoso', '22.90', 'Tres Cantos', 'si'),
('WEB-10462', 'Elena  Iglesias Álvarez', '  elena.iglesias@example.net ', '0034610249200', '2025-10-11', 'Albariño x6', 'blanco', '88.90', 'Leganés', 'si'),
('WEB-10409', 'Diego Cortes Sanchez', '  diego.cortes@example.net ', '626-206-788', '2026-01-14', 'Champagne brut x3', 'espumoso', '121.90', 'Getafe', 'si'),
('WEB-10591', 'adrián méndez calvo', 'Adrian.mendez@example.org', '+34 665 638 109', '2024-07-02', 'Verdejo Rueda x6', 'blanco', '58.90', 'Getafe', 'si'),
('WEB-10464', 'Raquel  Vázquez Prieto', 'Raquel.vazquez@mail.example.net', '615 52 10 95', '2025-04-06', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Pozuelo', 'si'),
('WEB-10143', 'Diego  Ramos Guerrero', 'diego.ramos@example.org', '682-447-848', '2024-12-02', 'Albariño x3', 'blanco', '46.90', 'Getafe', 'no'),
('WEB-10150', 'Ainhoa  Guerrero Castillo', 'ainhoa.guerrero@example.com', '0034628358634', '2024-01-15', 'Fino de Jerez x6', 'generoso', '64.90', 'Tres Cantos', 'no'),
('WEB-10590', 'Adrián Méndez Calvo', 'adrian.mendez@example.org', '665638109', '2024-02-09', 'Godello x3', 'blanco', '55.90', 'Getafe', 'si'),
('WEB-10328', 'Adrián Rubio Fernández', 'adrian.rubio@example.net', '(605) 460 397', '2026-01-11', 'Champagne brut x6', 'espumoso', '238.90', 'Getafe', 'no'),
('WEB-10111', 'Noelia Álvarez Méndez', 'NOELIA.ALVAREZ@MAIL.EXAMPLE.NET', '629 97 65 58', '2024-01-13', 'Ribera crianza x6', 'tinto', '100.90', 'Las Rozas', 'no'),
('WEB-10362', 'Mario  Núñez Gil', 'mario.nunez@mail.example.net', '643302849', '2024-12-03', 'Rosado de Navarra x3', 'rosado', '31.90', 'Las Rozas', 'si'),
('WEB-10452', 'Marta  Romero Medina', 'Marta.romero@example.org', '626-543-379', '2025-05-28', 'Rosado Cigales x3', 'rosado', '34.90', 'Madrid', 'si'),
('WEB-10236', 'Irene Guerrero Gil', 'irene.guerrero@correo.example.com', '686-603-535', '2024-01-14', 'Pedro Ximénez x3', 'generoso', '58.90', 'Tres Cantos', 'si'),
('WEB-10544', 'Tomas Vazquez Garcia', 'TOMAS.VAZQUEZ@CORREO.EXAMPLE.COM', '(617) 825 362', '2025-07-02', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Las Rozas', 'si'),
('WEB-10358', 'Laura  Blanco Gómez', 'Laura.blanco@mail.example.net', '637-868-331', '2024-06-10', 'Pedro Ximénez x3', 'generoso', '58.90', 'Getafe', 'si'),
('WEB-10084', 'Rocío Gil Santos', '  rocio.gil@example.com ', '681 20 73 27', '2026-08-08', 'Ribera crianza x2', 'tinto', '36.90', 'Pozuelo', 'si'),
('WEB-10306', 'Ainhoa López Castillo', '  ainhoa.lopez@example.org ', '668 82 97 45', '2025-03-25', 'Fino de Jerez x6', 'generoso', '64.90', 'Madrid', 'si'),
('WEB-10298', 'Sofía  Castro Moreno', '  sofia.castro@mail.example.net ', '659 42 20 50', '2025-12-12', 'Fino de Jerez x3', 'generoso', '34.90', 'Majadahonda', 'no'),
('WEB-10017', 'Diego Romero Calvo', '  diego.romero@correo.example.com ', '0034643113461', '2025-07-31', 'Rosado Cigales x3', 'rosado', '34.90', 'Madrid', 'si'),
('WEB-10366', 'Mario Núñez Gil', 'mario.nunez@mail.example.net', '+34 643 302 849', '2025-11-24', 'Rosado de Navarra x1', 'rosado', '13.90', 'Las Rozas', 'si'),
('WEB-10094', 'Sofia Mendez Castro', '  sofia.mendez@mail.example.net ', '0034619755367', '2024-09-20', 'Champagne brut x3', 'espumoso', '121.90', 'Getafe', 'si'),
('WEB-10286', 'Ivan Lopez Sanchez', 'ivan.lopez@example.org', '(635) 992 658', '2024-03-05', 'Txakoli x3', 'blanco', '40.90', 'Las Rozas', 'no'),
('WEB-10197', 'HUGO SANTOS MORENO', 'hugo.santos@correo.example.com', '642-434-731', '2026-11-07', 'Cava brut nature x1', 'espumoso', '15.90', 'Pozuelo', 'no'),
('WEB-10405', 'Claudia Cano García', 'claudia.cano@example.net', '630 12 21 80', '2026-11-09', 'Toro roble x3', 'tinto', '43.90', 'Madrid', 'si'),
('WEB-10582', 'Daniel  Álvarez Blanco', 'DANIEL.ALVAREZ@EXAMPLE.COM', '0034634355972', '2024-01-16', 'Ribera crianza x1', 'tinto', '20.90', 'Las Rozas', 'no'),
('WEB-10222', 'IVÁN TORRES MUÑOZ', 'Ivan.torres@example.com', '609-361-619', '2026-10-24', 'Priorat joven x1', 'tinto', '23.90', 'Alcobendas', 'si'),
('WEB-10482', 'Laura García Gil', '', '697 49 47 59', '2026-08-23', 'Albariño x1', 'blanco', '18.90', 'Getafe', 'si'),
('WEB-10127', 'Laura Calvo Guerrero', '  laura.calvo@correo.example.com ', '+34 605 806 633', '2025-08-03', 'Rosado Cigales x6', 'rosado', '64.90', 'Madrid', 'si'),
('WEB-10307', 'CARMEN RAMOS MOLINA', 'carmen.ramos@example.org', '0034613991887', '2024-11-02', 'Amontillado x2', 'generoso', '46.90', 'Majadahonda', 'no'),
('WEB-10493', 'íñigo iglesias sánchez', 'Inigo.iglesias@mail.example.net', '684 34 39 65', '2024-12-31', 'Amontillado x2', 'generoso', '46.90', 'Tres Cantos', 'si'),
('WEB-10113', 'NOELIA ÁLVAREZ MÉNDEZ', 'NOELIA.ALVAREZ@MAIL.EXAMPLE.NET', '629 97 65 58', '2024-05-16', 'Priorat joven x6', 'tinto', '118.90', 'Las Rozas', 'no'),
('WEB-10567', 'ADRIÁN ÁLVAREZ BLANCO', 'adrian.alvarez@correo.example.com', '+34 624 234 273', '2024-06-08', 'Godello x6', 'blanco', '106.90', 'Tres Cantos', 'no'),
('WEB-10083', 'Rocío Gil Santos', 'rocio.gil@example.com', '681-207-327', '2026-06-25', 'Ribera crianza x12', 'tinto', '196.90', 'Pozuelo', 'si'),
('WEB-10141', 'inés rubio ramos', 'ines.rubio@mail.example.net', '+34 691 388 822', '2024-12-31', 'Champagne brut x1', 'espumoso', '43.90', 'Madrid', 'no'),
('WEB-10433', 'Begoña Castillo Pérez', '  begona.castillo@example.com ', '0034636107974', '2024-02-11', 'Rosado de Navarra x1', 'rosado', '13.90', 'Pozuelo', 'no'),
('WEB-10039', 'IRENE MUÑOZ SANTOS', 'IRENE.MUNOZ@CORREO.EXAMPLE.COM', '0034633906977', '2025-07-29', 'Rosado Cigales x3', 'rosado', '34.90', 'Tres Cantos', 'si'),
('WEB-10434', 'BEGOÑA CASTILLO PÉREZ', 'begona.castillo@example.com', '0034636107974', '2024-12-23', 'Fino de Jerez x2', 'generoso', '24.90', 'Pozuelo', 'no'),
('WEB-10488', 'julia pérez fernández', 'julia.perez@mail.example.net', '0034634341342', '2024-06-10', 'Rosado de Navarra x3', 'rosado', '31.90', 'Tres Cantos', 'no'),
('WEB-10060', 'Javier Pérez Muñoz', 'javier.perez@example.org', '(615) 775 354', '2024-02-05', 'Rosado Cigales x2', 'rosado', '24.90', 'Majadahonda', 'no'),
('WEB-10221', 'Alba Guerrero Gil', 'Alba.guerrero@example.com', '+34 617 160 503', '2025-03-06', 'Rioja reserva x3', 'tinto', '70.90', 'Alcobendas', 'si'),
('WEB-10118', 'noelia álvarez méndez', 'NOELIA.ALVAREZ@MAIL.EXAMPLE.NET', '0034629976558', '2025-11-08', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Las Rozas', 'no'),
('WEB-10067', 'Laura  Moreno Garrido', 'LAURA.MORENO@EXAMPLE.ORG', '618 40 76 84', '2026-06-07', 'Pedro Ximénez x1', 'generoso', '22.90', 'Majadahonda', 'si'),
('WEB-10289', 'Andrés Medina Pérez', 'andres.medina@mail.example.net', '0034689920225', '2025-08-29', 'Amontillado x2', 'generoso', '46.90', 'Majadahonda', 'si'),
('WEB-10193', 'hugo santos moreno', 'Hugo.santos@correo.example.com', '642 43 47 31', '2026-03-31', 'Rosado Cigales x6', 'rosado', '64.90', 'Pozuelo', 'no'),
('WEB-10300', 'Javier  Sanz Cortés', 'Javier.sanz@example.org', '639313283', '2025-09-18', 'Pedro Ximénez x2', 'generoso', '40.90', 'Tres Cantos', 'no'),
('WEB-10088', 'Víctor Navarro García', '  victor.navarro@example.com ', '+34 656 267 861', '2026-11-05', 'Amontillado x6', 'generoso', '130.90', 'Alcobendas', 'si'),
('WEB-10360', 'Laura Blanco Gomez', 'Laura.blanco@mail.example.net', '637 86 83 31', '2025-01-17', 'Amontillado x1', 'generoso', '25.90', 'Getafe', 'si'),
('WEB-10195', 'Hugo Santos Moreno', '  hugo.santos@correo.example.com ', '(642) 434 731', '2026-08-15', 'Bierzo mencía x6', 'tinto', '94.90', 'Pozuelo', 'no'),
('WEB-10439', 'Laura Méndez Santos', 'Laura.mendez@example.com', '692-949-963', '2024-07-20', 'Albariño x2', 'blanco', '32.90', 'Madrid', 'no'),
('WEB-10501', 'Óscar  Marín Ortiz', 'Oscar.marin@example.org', '624078220', '2026-11-08', 'Albariño x12', 'blanco', '172.90', 'Madrid', 'si'),
('WEB-10161', 'Sofia Lopez Guerrero', '  sofia.lopez@mail.example.net ', '669-703-765', '2026-04-25', 'Godello x1', 'blanco', '21.90', 'Majadahonda', 'si'),
('WEB-10383', 'María Gil Álvarez', 'Maria.gil@example.org', '657473230', '2025-02-27', 'Rosado Cigales x1', 'rosado', '14.90', 'Leganés', 'si'),
('WEB-10329', 'Adrián  Rubio Fernández', '  adrian.rubio@example.net ', '605 46 03 97', '2026-01-15', 'Corpinnat reserva x12', 'espumoso', '292.90', 'Getafe', 'no'),
('WEB-10078', 'RAMÓN ROMERO RUIZ', 'ramon.romero@example.net', '631 08 28 36', '2026-08-02', 'Rosado Cigales x6', 'rosado', '64.90', 'Getafe', 'no'),
('WEB-10556', 'Andrés Blanco Muñoz', 'ANDRES83@EXAMPLE.COM', '+34 635 234 339', '2026-08-17', 'Ribera crianza x2', 'tinto', '36.90', 'Madrid', 'no'),
('WEB-10044', 'Mario García Cortés', '  mario.garcia@mail.example.net ', '680 69 18 14', '2025-05-23', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Pozuelo', 'si'),
('WEB-10564', 'Raquel Ramos Torres', 'raquel.ramos@correo.example.com', '629497900', '2025-02-06', 'Txakoli x3', 'blanco', '40.90', 'Majadahonda', 'si'),
('WEB-10446', 'SOFÍA SANTOS GUERRERO', 'sofia.santos@example.org', '668-001-493', '2026-04-27', 'Corpinnat reserva x2', 'espumoso', '52.90', 'Las Rozas', 'si'),
('WEB-10266', 'Nuria Sanz Torres', 'NURIA84@EXAMPLE.NET', '675668664', '2024-10-22', 'Priorat joven x3', 'tinto', '61.90', 'Madrid', 'si'),
('WEB-10194', 'Hugo Santos Moreno', 'hugo.santos@correo.example.com', '642-434-731', '2026-04-01', 'Fino de Jerez x3', 'generoso', '34.90', 'Pozuelo', 'no'),
('WEB-10403', 'claudia cano garcía', '  claudia.cano@example.net ', '(630) 122 180', '2026-06-23', 'Toro roble x6', 'tinto', '82.90', 'Madrid', 'si'),
('WEB-10299', 'LAURA MEDINA LÓPEZ', 'LAURA.MEDINA@EXAMPLE.COM', '660 80 26 95', '2026-10-24', 'Priorat joven x3', 'tinto', '61.90', 'Getafe', 'no'),
('WEB-10440', 'Laura Mendez Santos', 'Laura.mendez@example.com', '692 94 99 63', '2025-11-17', 'Albariño x6', 'blanco', '88.90', 'Madrid', 'no'),
('WEB-10285', 'Ana  Torres Martínez', 'Sergio.ortiz@mail.example.net', '(686) 597 079', '2024-06-21', 'Rosado Cigales x6', 'rosado', '64.90', 'Pozuelo', 'si'),
('WEB-10469', 'Noelia Medina Garcia', 'noelia.medina2@example.net', '+34 665 216 739', '2025-09-19', 'Albariño x6', 'blanco', '88.90', 'Getafe', 'si'),
('WEB-10376', 'CLAUDIA PRIETO NÚÑEZ', 'claudia.prieto@example.com', '(666) 652 320', '2025-06-03', 'Godello x1', 'blanco', '21.90', 'Las Rozas', 'no'),
('WEB-10180', 'Daniel Ramos Guerrero', 'daniel.ramos@example.com', '+34 620 389 928', '2025-06-02', 'Ribera crianza x2', 'tinto', '36.90', 'Madrid', 'si'),
('WEB-10087', 'Víctor Navarro García', 'victor.navarro@example.com', '656267861', '2026-07-22', 'Txakoli x6', 'blanco', '76.90', 'Alcobendas', 'si'),
('WEB-10437', 'NOELIA NAVARRO CALVO', '', '(689) 284 112', '2026-11-05', 'Champagne brut x1', 'espumoso', '43.90', 'Alcobendas', 'si'),
('WEB-10192', 'HUGO SANTOS MORENO', '  hugo.santos@correo.example.com ', '0034642434731', '2025-12-26', 'Corpinnat reserva x6', 'espumoso', '148.90', 'Pozuelo', 'no'),
('WEB-10069', 'raquel prieto domínguez', 'raquel.prieto@mail.example.net', '669 24 55 25', '2024-07-31', 'Champagne brut x3', 'espumoso', '121.90', 'Majadahonda', 'si'),
('WEB-10016', 'Jorge  Ramos Castro', 'jorge.ramos@example.net', '+34 680 372 422', '2026-03-14', 'Fino de Jerez x6', 'generoso', '64.90', 'Leganés', 'si'),
('WEB-10037', 'VÍCTOR IGLESIAS DÍAZ', 'VICTOR.IGLESIAS@EXAMPLE.COM', '682 28 37 17', '2026-11-09', 'Verdejo Rueda x2', 'blanco', '22.90', 'Alcobendas', 'si'),
('WEB-10264', 'elena rubio torres', 'elena.rubio@example.net', '640 55 43 31', '2025-07-20', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Majadahonda', 'si'),
('WEB-10267', 'nuria sanz torres', 'nuria.sanz@example.com', '675-668-664', '2026-01-18', 'Rosado Cigales x3', 'rosado', '34.90', 'Madrid', 'si'),
('WEB-10212', 'Óscar Martínez Cano', 'Oscar.martinez@example.net', '690668276', '2026-10-04', 'Priorat joven x2', 'tinto', '42.90', 'Madrid', 'no'),
('WEB-10025', 'Alba Moreno Gomez', 'alba.moreno@mail.example.net', '656-620-209', '2026-02-24', 'Fino de Jerez x3', 'generoso', '34.90', 'Tres Cantos', 'si'),
('WEB-10320', 'Martín  Díaz Méndez', 'Martin.diaz@mail.example.net', '628 33 18 01', '2024-09-21', 'Bierzo mencía x6', 'tinto', '94.90', 'Pozuelo', 'si'),
('WEB-10476', 'Laura García Gil', 'LAURA.GARCIA@CORREO.EXAMPLE.COM', '+34 697 494 759', '2025-03-10', 'Ribera crianza x3', 'tinto', '52.90', 'Getafe', 'si'),
('WEB-10511', 'Ramón Díaz Ortiz', 'ramon.diaz@example.org', '(609) 184 558', '2025-07-08', 'Rosado de Navarra x3', 'rosado', '31.90', 'Madrid', 'no'),
('WEB-10589', 'daniel álvarez blanco', 'Daniel.alvarez@example.com', '634355972', '2026-09-02', 'Rioja reserva x6', 'tinto', '136.90', 'Las Rozas', 'no'),
('WEB-10351', 'Rubén Martínez Ortiz', '  ruben.martinez@correo.example.com ', '648-565-495', '2024-09-03', 'Fino de Jerez x3', 'generoso', '34.90', 'Las Rozas', 'no'),
('WEB-10536', 'Pablo  Rubio Sanz', 'Pablo.rubio@example.net', '673 13 89 11', '2026-02-07', 'Amontillado x6', 'generoso', '130.90', 'Leganés', 'no'),
('WEB-10223', 'Ramon Sanz Moreno', 'Ramon.sanz@example.net', '(634) 167 190', '2025-06-21', 'Rosado Cigales x6', 'rosado', '64.90', 'Majadahonda', 'no'),
('WEB-10009', 'Maria Molina Ortiz', '', '0034677367274', '2025-10-28', 'Amontillado x3', 'generoso', '67.90', 'Getafe', 'si'),
('WEB-10146', 'Marta Domínguez Ramos', 'marta.dominguez@mail.example.net', '657 14 41 11', '2025-04-19', 'Fino de Jerez x2', 'generoso', '24.90', 'Alcobendas', 'no'),
('WEB-10423', 'Irene Sanz Méndez', 'IRENE.SANZ2@EXAMPLE.COM', '672-360-566', '2026-09-30', 'Cava brut nature x6', 'espumoso', '70.90', 'Las Rozas', 'no'),
('WEB-10543', 'Tomás  Vázquez García', 'TOMAS.VAZQUEZ@CORREO.EXAMPLE.COM', '(617) 825 362', '2024-04-06', 'Corpinnat reserva x2', 'espumoso', '52.90', 'Las Rozas', 'si'),
('WEB-10122', 'víctor lozano castro', 'VICTOR.LOZANO@EXAMPLE.ORG', '(691) 888 689', '2024-12-28', 'Albariño x2', 'blanco', '32.90', 'Tres Cantos', 'si'),
('WEB-10153', 'Ainhoa Guerrero Castillo', 'Ainhoa.guerrero@example.com', '+34 628 358 634', '2024-08-13', 'Amontillado x3', 'generoso', '67.90', 'Tres Cantos', 'no'),
('WEB-10082', 'Rocio Gil Santos', 'rocio.gil@example.com', '0034681207327', '2025-12-16', 'Albariño x6', 'blanco', '88.90', 'Pozuelo', 'si'),
('WEB-10049', 'Jorge Mendez Munoz', 'jorge.mendez@correo.example.com', '+34 686 840 772', '2024-12-05', 'Verdejo Rueda x6', 'blanco', '58.90', 'Leganés', 'si'),
('WEB-10063', 'Lucía Serrano Romero', '  lucia.serrano@mail.example.net ', '669 53 85 22', '2025-03-29', 'Txakoli x2', 'blanco', '28.90', 'Las Rozas', 'no'),
('WEB-10525', 'Inés  Iglesias Muñoz', 'Ines.iglesias@example.net', '0034684916872', '2025-06-12', 'Ribera crianza x2', 'tinto', '36.90', 'Tres Cantos', 'no');
insert into source_online_orders (order_id, customer_name, email, phone, ordered_at, product, wine_style, amount_eur, shipping_city, newsletter_optin) values
('WEB-10542', 'Tomás Vázquez García', 'tomas.vazquez@correo.example.com', '+34 617 825 362', '2024-01-20', 'Rosado de Navarra x6', 'rosado', '58.90', 'Las Rozas', 'si'),
('WEB-10220', 'Alba Guerrero Gil', 'alba.guerrero@example.com', '0034617160503', '2025-01-16', 'Godello x1', 'blanco', '21.90', 'Alcobendas', 'si'),
('WEB-10498', 'Óscar Marín Ortiz', 'oscar.marin@example.org', '(624) 078 220', '2025-05-18', 'Amontillado x6', 'generoso', '130.90', 'Madrid', 'si'),
('WEB-10158', 'Sofía López Guerrero', '  sofia.lopez@mail.example.net ', '0034669703765', '2024-09-25', 'Amontillado x6', 'generoso', '130.90', 'Majadahonda', 'si'),
('WEB-10058', 'Iván Prieto Serrano', 'IVAN.PRIETO@EXAMPLE.ORG', '696921659', '2026-05-12', 'Ribera crianza x6', 'tinto', '100.90', 'Leganés', 'si'),
('WEB-10272', 'Jorge Garrido Méndez', 'Jorge.garrido@mail.example.net', '+34 694 343 590', '2024-03-01', 'Rosado de Navarra x6', 'rosado', '58.90', 'Las Rozas', 'si'),
('WEB-10250', 'RAQUEL SERRANO VÁZQUEZ', 'RAQUEL.SERRANO@CORREO.EXAMPLE.COM', '611 43 89 49', '2024-01-08', 'Corpinnat reserva x6', 'espumoso', '148.90', 'Getafe', 'si'),
('WEB-10043', 'Irene  Muñoz Santos', 'IRENE.MUNOZ@CORREO.EXAMPLE.COM', '(633) 906 977', '2026-10-13', 'Priorat joven x3', 'tinto', '61.90', 'Tres Cantos', 'si'),
('WEB-10070', 'Sergio Navarro Domínguez', 'sergio.navarro@mail.example.net', '690891321', '2025-08-17', 'Rosado de Navarra x3', 'rosado', '31.90', 'Tres Cantos', 'si'),
('WEB-10119', 'Noelia  Álvarez Méndez', '  noelia.alvarez@mail.example.net ', '629 97 65 58', '2026-09-23', 'Bierzo mencía x6', 'tinto', '94.90', 'Las Rozas', 'no'),
('WEB-10265', 'Nuria Sanz Torres', 'Nuria.sanz@', '675-668-664', '2024-10-09', 'Priorat joven x6', 'tinto', '118.90', 'Madrid', 'si'),
('WEB-10549', 'sergio ortiz vázquez', 'sergio.ortiz@mail.example.net', '(637) 411 628', '2025-07-13', 'Rosado de Navarra x6', 'rosado', '58.90', 'Pozuelo', 'si'),
('WEB-10055', 'Iván  Prieto Serrano', '  ivan.prieto@example.org ', '+34 696 921 659', '2025-12-01', 'Priorat joven x1', 'tinto', '23.90', 'Leganés', 'si'),
('WEB-10449', 'María Cano Castillo', 'maria.cano@example.org', '690617063', '2025-12-09', 'Corpinnat reserva x3', 'espumoso', '76.90', 'Alcobendas', 'si'),
('WEB-10014', 'Jorge Ramos Castro', 'JORGE.RAMOS@EXAMPLE.NET', '680-372-422', '2024-07-21', 'Pedro Ximénez x6', 'generoso', '112.90', 'Leganés', 'si'),
('WEB-10420', 'Rocío Muñoz Garrido', 'Rocio.munoz@example.net', '686-540-689', '2024-03-25', 'Albariño x2', 'blanco', '32.90', 'Leganés', 'si'),
('WEB-10471', 'Andrés Serrano Álvarez', 'andres.serrano@example.org', '697-063-197', '2024-07-01', 'Bierzo mencía x3', 'tinto', '49.90', 'Getafe', 'no'),
('WEB-10157', 'Sofía  López Guerrero', 'sofia.lopez@mail.example.net', '0034669703765', '2024-01-16', 'Amontillado x6', 'generoso', '130.90', 'Majadahonda', 'si'),
('WEB-10188', 'Laura Molina Castillo', 'Laura.molina@example.com', '0034686718421', '2026-11-17', 'Rosado Cigales x2', 'rosado', '24.90', 'Alcobendas', 'si'),
('WEB-10244', 'Maria Cortes Ortiz', 'maria.cortes@example.net', '+34 698 787 826', '2026-01-27', 'Pedro Ximénez x6', 'generoso', '112.90', 'Pozuelo', 'si'),
('WEB-10248', 'Ainhoa  Molina Ortiz', 'ainhoa.molina@mail.example.net', '(670) 336 011', '2025-04-28', 'Rosado Cigales x3', 'rosado', '34.90', 'Madrid', 'si'),
('WEB-10559', 'RAQUEL IGLESIAS ORTIZ', 'RAQUEL.IGLESIAS@EXAMPLE.ORG', '0034666658376', '2025-03-26', 'Ribera crianza x3', 'tinto', '52.90', 'Majadahonda', 'si'),
('WEB-10357', 'RAQUEL MUÑOZ ORTIZ', 'Raquel.munoz@example.net', '688332144', '2025-06-21', 'Toro roble x3', 'tinto', '43.90', 'Pozuelo', 'si'),
('WEB-10126', 'NOELIA TORRES SERRANO', 'noelia.torres@example.net', '670 66 62 02', '2026-06-23', 'Ribera crianza x1', 'tinto', '20.90', 'Alcobendas', 'si'),
('WEB-10186', 'Laura Molina Castillo', 'laura.molina@example.com', '686-718-421', '2025-11-16', 'Toro roble x1', 'tinto', '17.90', 'Alcobendas', 'si'),
('WEB-10105', 'marta muñoz lópez', '  marta.munoz@example.org ', '0034681424783', '2024-12-30', 'Txakoli x1', 'blanco', '16.90', 'Leganés', 'si'),
('WEB-10104', 'Raquel Navarro Blanco', 'raquel.navarro@correo.example.com', '609 23 43 48', '2024-06-30', 'Fino de Jerez x2', 'generoso', '24.90', 'Pozuelo', 'no');
-- source_online_orders: 627 filas

truncate source_store_tickets restart identity cascade;
insert into source_store_tickets (ticket_id, sold_at, customer_email, product, wine_style, amount_eur) values
('T-50430', '10/06/2024', '', 'Godello x3', 'blanco', '51.00'),
('T-50425', '18/09/2024', '', 'Txakoli x3', 'blanco', '36.00'),
('T-50511', '28/03/2025', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50463', '31/05/2025', 'LUCIA.MUNOZ2@MAIL.EXAMPLE.NET', 'Corpinnat reserva x2', 'espumoso', '48.00'),
('T-50136', '23/07/2024', '', 'Amontillado x3', 'generoso', '63.00'),
('T-50321', '08/07/2025', 'alba.marin@correo.example.com', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50271', '25/10/2025', 'noelia.nunez@mail.example.net', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50019', '29/07/2026', '  tomas.guerrero@example.org ', 'Fino de Jerez x2', 'generoso', '20.00'),
('T-50097', '02/10/2026', 'Jose.alvarez@example.org', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50418', '28/01/2025', 'victor.munoz@correo.example.com', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50474', '20/08/2024', '', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50506', '15/08/2024', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50215', '03/06/2026', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50112', '14/04/2025', '', 'Txakoli x1', 'blanco', '12.00'),
('T-50349', '08/10/2024', '', 'Toro roble x2', 'tinto', '26.00'),
('T-50523', '25/01/2026', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50378', '28/09/2025', '  ainhoa.romero@example.net ', 'Txakoli x2', 'blanco', '24.00'),
('T-50396', '11/01/2024', 'BEGONA.SANZ@CORREO.EXAMPLE.COM', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50462', '18/02/2025', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50203', '06/05/2024', '', 'Rosado Cigales x2', 'rosado', '20.00'),
('T-50212', '29/09/2026', '  lucia.prieto@mail.example.net ', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50376', '26/01/2025', '', 'Pedro Ximénez x2', 'generoso', '36.00'),
('T-50187', '15/07/2024', '', 'Priorat joven x3', 'tinto', '57.00'),
('T-50147', '23/01/2024', 'RAQUEL.GIL@EXAMPLE.COM', 'Champagne brut x2', 'espumoso', '78.00'),
('T-50280', '01/04/2025', '', 'Albariño x1', 'blanco', '14.00'),
('T-50126', '24/04/2024', 'INIGO.GUERRERO@CORREO.EXAMPLE.COM', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50345', '11/03/2024', '', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50487', '15/06/2024', '', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50102', '05/04/2025', '', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50153', '06/09/2025', '  andres.calvo@example.com ', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50501', '07/11/2025', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50160', '17/02/2025', '', 'Pedro Ximénez x2', 'generoso', '36.00'),
('T-50480', '09/11/2025', '  carmen.molina@correo.example.com ', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50219', '02/07/2025', 'Ana.diaz@example.org', 'Txakoli x1', 'blanco', '12.00'),
('T-50163', '14/11/2025', '', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50114', '11/05/2026', '  sofia.lopez@mail.example.net ', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50441', '30/03/2024', 'lucia.lopez@example.com', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50276', '08/03/2025', 'irene.alvarez@example.org', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50052', '30/09/2024', 'lucia.torres@example.com', 'Amontillado x1', 'generoso', '21.00'),
('T-50384', '14/05/2025', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50524', '06/06/2026', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50438', '07/12/2024', 'tomas.sanchez@example.com', 'Bierzo mencía x3', 'tinto', '45.00'),
('T-50411', '01/06/2025', 'marta.munoz@example.com', 'Albariño x2', 'blanco', '28.00'),
('T-50352', '22/10/2026', '', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50455', '03/03/2025', 'noelia.munoz@example.com', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50464', '16/08/2025', 'LUCIA.MUNOZ2@MAIL.EXAMPLE.NET', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50289', '21/05/2026', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50322', '07/05/2024', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50278', '14/07/2026', '', 'Rioja reserva x3', 'tinto', '66.00'),
('T-50338', '05/05/2025', 'martin.castillo@example.net', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50225', '21/07/2025', '', 'Godello x3', 'blanco', '51.00'),
('T-50502', '31/10/2025', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50365', '11/11/2026', '', 'Rioja reserva x1', 'tinto', '22.00'),
('T-50417', '11/11/2024', '', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50303', '23/10/2025', 'Marta.molina@example.net', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50154', '17/04/2026', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50486', '11/08/2025', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50254', '12/03/2024', '', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50387', '11/03/2025', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50073', '22/07/2024', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50252', '08/06/2024', '', 'Toro roble x1', 'tinto', '13.00'),
('T-50492', '27/05/2025', '  andres.perez@example.net ', 'Rioja reserva x1', 'tinto', '22.00'),
('T-50186', '06/06/2024', 'ainhoa.romero@example.org', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50299', '26/07/2025', '', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50293', '18/04/2025', 'sofia.perez@example.org', 'Godello x3', 'blanco', '51.00'),
('T-50177', '24/09/2024', 'ALBA.GUERRERO@EXAMPLE.COM', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50359', '09/07/2025', 'begona.serrano@example.org', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50457', '27/09/2024', '', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50422', '24/04/2026', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50348', '18/11/2025', 'irene.dominguez@mail.example.net', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50200', '04/03/2025', 'martin.moreno@example.com', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50016', '07/10/2024', 'Tomas.guerrero@example.org', 'Pedro Ximénez x2', 'generoso', '36.00'),
('T-50355', '31/08/2026', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50199', '08/08/2024', 'Martin.moreno@example.com', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50173', '17/04/2024', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50023', '17/09/2025', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50025', '23/07/2026', 'irene.munoz@correo.example.com', 'Godello x1', 'blanco', '17.00'),
('T-50146', '11/12/2025', 'laura.molina@example.com', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50250', '06/10/2026', '  ruben.gomez@example.org ', 'Txakoli x1', 'blanco', '12.00'),
('T-50101', '15/12/2024', 'Marta.dominguez@mail.example.net', 'Amontillado x2', 'generoso', '42.00'),
('T-50049', '17/05/2025', 'IRENE.RAMOS@MAIL.EXAMPLE.NET', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50048', '26/05/2024', 'Irene.ramos@mail.example.net', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50184', '17/05/2026', '  tomas.gil@example.org ', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50221', '16/04/2024', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50429', '21/06/2026', '', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50140', '28/10/2024', 'ainhoa.serrano@example.com', 'Priorat joven x1', 'tinto', '19.00'),
('T-50107', '24/11/2026', '  jorge.alvarez@example.net ', 'Rosado Cigales x2', 'rosado', '20.00'),
('T-50231', '23/04/2024', '', 'Priorat joven x2', 'tinto', '38.00'),
('T-50529', '26/01/2024', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50382', '17/01/2025', 'rocio.serrano@example.com', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50104', '04/01/2026', '', 'Fino de Jerez x2', 'generoso', '20.00'),
('T-50267', '14/06/2026', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50032', '27/09/2025', 'Jorge.mendez@correo.example.com', 'Albariño x2', 'blanco', '28.00'),
('T-50202', '14/03/2024', 'ainhoa.molina@mail.example.net', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50402', '14/11/2025', '', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50268', '01/07/2026', 'diego.cortes@example.net', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50172', '01/03/2026', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50392', '20/09/2025', 'Julia.castro@mail.example.net', 'Toro roble x3', 'tinto', '39.00'),
('T-50190', '20/09/2026', 'Julia.marin@example.org', 'Albariño x2', 'blanco', '28.00'),
('T-50071', '09/01/2024', '', 'Rioja reserva x3', 'tinto', '66.00'),
('T-50410', '22/06/2024', '  marta.munoz@example.com ', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50005', '19/04/2025', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50211', '01/09/2026', 'andres.medina@mail.example.net', 'Champagne brut x2', 'espumoso', '78.00'),
('T-50373', '30/01/2024', '', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50503', '04/12/2026', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50174', '26/10/2024', '', 'Albariño x1', 'blanco', '14.00'),
('T-50137', '06/05/2025', '', 'Txakoli x1', 'blanco', '12.00'),
('T-50021', '16/04/2024', '', 'Champagne brut x2', 'espumoso', '78.00'),
('T-50507', '04/05/2024', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50083', '07/01/2025', '', 'Priorat joven x1', 'tinto', '19.00'),
('T-50385', '18/07/2026', 'nuria.ortiz@example.net', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50012', '15/10/2024', '', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50249', '22/03/2024', 'RUBEN.GOMEZ@EXAMPLE.ORG', 'Godello x2', 'blanco', '34.00'),
('T-50395', '23/06/2024', '  jorge.santos@correo.example.com ', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50437', '06/11/2024', '  tomas.sanchez@example.com ', 'Rioja reserva x3', 'tinto', '66.00'),
('T-50388', '15/10/2025', 'JULIA.SERRANO@CORREO.EXAMPLE.COM', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50407', '18/11/2026', 'Noelia.sanchez@mail.example.net', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50481', '07/02/2026', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50043', '26/07/2024', 'alba.lozano@example.net', 'Godello x1', 'blanco', '17.00'),
('T-50482', '14/11/2026', 'Carmen.molina@correo.example.com', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50518', '04/04/2026', '', 'Txakoli x1', 'blanco', '12.00'),
('T-50415', '30/08/2025', '', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50476', '13/06/2025', 'ADRIAN.MENDEZ@EXAMPLE.ORG', 'Godello x3', 'blanco', '51.00'),
('T-50201', '05/05/2025', 'Martin.moreno@example.com', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50489', '22/06/2025', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50314', '28/04/2025', 'Marta.romero@example.org', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50285', '27/08/2024', '', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50467', '09/09/2025', 'lucia.munoz2@mail.example.net', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50110', '28/10/2024', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50295', '11/06/2026', 'Begona.castillo@example.com', 'Godello x2', 'blanco', '34.00'),
('T-50401', '12/04/2024', '', 'Priorat joven x1', 'tinto', '19.00'),
('T-50259', '26/07/2024', '  julia.moreno@example.net ', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50363', '25/05/2026', 'Oscar.marin@example.org', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50325', '18/09/2024', '  elena.iglesias@example.net ', 'Txakoli x3', 'blanco', '36.00'),
('T-50124', '20/09/2024', '  alvaro.gomez@example.com ', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50086', '25/03/2024', '  mario.calvo@example.org ', 'Ribera crianza x2', 'tinto', '32.00'),
('T-50056', '29/12/2025', 'ADRIAN.PRIETO@CORREO.EXAMPLE.COM', 'Txakoli x1', 'blanco', '12.00'),
('T-50217', '01/08/2024', 'Ana.diaz@example.org', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50400', '02/11/2026', 'diego.castillo@example.org', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50336', '21/07/2025', 'noelia.medina2@example.net', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50218', '25/05/2025', 'Ana.diaz@example.org', 'Txakoli x1', 'blanco', '12.00'),
('T-50394', '29/03/2024', 'JORGE.SANTOS@CORREO.EXAMPLE.COM', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50337', '07/03/2024', 'martin.castillo@example.net', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50085', '15/05/2025', 'Carmen.santos@example.com', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50183', '14/04/2026', '', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50281', '30/08/2025', 'rocio.munoz@example.net', 'Txakoli x1', 'blanco', '12.00'),
('T-50286', '15/02/2025', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50360', '04/04/2024', '  oscar.marin@example.org ', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50530', '20/08/2026', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50256', '17/12/2025', 'ELENA.MEDINA@EXAMPLE.NET', 'Amontillado x1', 'generoso', '21.00'),
('T-50130', '19/03/2024', 'javier.gomez@example.org', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50216', '17/09/2024', 'CLAUDIA.SANZ@MAIL.EXAMPLE.NET', 'Albariño x2', 'blanco', '28.00'),
('T-50115', '15/06/2026', 'SOFIA.LOPEZ@MAIL.EXAMPLE.NET', 'Toro roble x3', 'tinto', '39.00'),
('T-50350', '01/05/2025', 'daniel.blanco@correo.example.com', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50464', '16/08/2025', 'LUCIA.MUNOZ2@MAIL.EXAMPLE.NET', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50234', '09/01/2025', 'Daniel.santos@example.com', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50093', '20/02/2025', '  hugo.lozano@example.net ', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50533', '08/10/2026', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50223', '23/03/2024', '  javier.gomez@example.com ', 'Rioja reserva x3', 'tinto', '66.00'),
('T-50458', '28/11/2024', '', 'Albariño x1', 'blanco', '14.00'),
('T-50088', '25/08/2024', '', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50069', '27/05/2026', '', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50121', '18/06/2026', 'diego.sanchez@example.com', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50064', '09/05/2024', '', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50118', '13/11/2024', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50324', '06/09/2024', 'ELENA.IGLESIAS@EXAMPLE.NET', 'Albariño x2', 'blanco', '28.00'),
('T-50292', '07/04/2024', 'SOFIA.PEREZ@EXAMPLE.ORG', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50391', '14/04/2025', 'julia.castro@mail.example.net', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50241', '07/06/2026', 'inigo.castro@example.net', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50515', '07/10/2026', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50150', '20/08/2024', '', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50169', '17/10/2026', '  tomas.munoz@mail.example.net ', 'Verdejo Rueda x3', 'blanco', '27.00'),
('T-50517', '09/03/2024', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50095', '03/03/2026', '', 'Priorat joven x1', 'tinto', '19.00'),
('T-50435', '04/10/2026', 'raquel.ramos@correo.example.com', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50233', '20/12/2024', '', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50158', '22/06/2024', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50274', '24/12/2024', '', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50044', '02/08/2024', 'ALBA.LOZANO@EXAMPLE.NET', 'Rioja reserva x3', 'tinto', '66.00'),
('T-50017', '11/03/2025', '', 'Amontillado x2', 'generoso', '42.00'),
('T-50465', '18/08/2025', 'lucia.munoz2@mail.example.net', 'Corpinnat reserva x2', 'espumoso', '48.00'),
('T-50326', '03/11/2024', '', 'Albariño x1', 'blanco', '14.00'),
('T-50148', '29/04/2025', '', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50116', '11/08/2026', '', 'Amontillado x2', 'generoso', '42.00'),
('T-50244', '27/11/2024', 'adrian.gil@example.org', 'Amontillado x1', 'generoso', '21.00'),
('T-50243', '07/12/2026', '', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50014', '25/07/2024', '', 'Amontillado x2', 'generoso', '42.00'),
('T-50370', '18/12/2024', '', 'Txakoli x2', 'blanco', '24.00'),
('T-50513', '17/09/2025', '', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50226', '02/01/2026', '', 'Godello x2', 'blanco', '34.00'),
('T-50421', '08/11/2025', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50308', '18/01/2024', '  sofia.santos@example.org ', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50266', '10/01/2025', '', 'Champagne brut x2', 'espumoso', '78.00'),
('T-50485', '27/07/2025', 'diego.dominguez@correo.example.com', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50214', '04/05/2024', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50414', '04/05/2025', 'raquel.iglesias2@example.net', 'Toro roble x1', 'tinto', '13.00'),
('T-50108', '24/05/2024', '', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50362', '24/03/2026', 'oscar.marin@example.org', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50006', '22/11/2024', 'victor.lozano@correo.example.com', 'Txakoli x1', 'blanco', '12.00'),
('T-50534', '13/06/2025', '', 'Cava brut nature x1', 'espumoso', '11.00');
insert into source_store_tickets (ticket_id, sold_at, customer_email, product, wine_style, amount_eur) values
('T-50058', '26/02/2025', '', 'Amontillado x2', 'generoso', '42.00'),
('T-50242', '16/09/2026', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50327', '05/06/2025', 'elena.iglesias@example.net', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50445', '18/07/2024', 'Sergio.prieto@correo.example.com', 'Amontillado x1', 'generoso', '21.00'),
('T-50213', '01/02/2024', '', 'Txakoli x2', 'blanco', '24.00'),
('T-50237', '25/07/2024', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50423', '27/11/2026', '', 'Godello x3', 'blanco', '51.00'),
('T-50434', '16/09/2026', '', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50331', '16/07/2026', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50167', '07/05/2024', '', 'Txakoli x3', 'blanco', '36.00'),
('T-50301', '08/03/2025', '', 'Rioja reserva x1', 'tinto', '22.00'),
('T-50372', '12/08/2025', '', 'Albariño x2', 'blanco', '28.00'),
('T-50454', '28/11/2024', 'noelia.munoz@example.com', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50346', '08/12/2024', '', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50302', '09/05/2025', 'marta.molina@example.net', 'Rioja reserva x1', 'tinto', '22.00'),
('T-50447', '12/07/2024', 'LUCIA.CASTRO@CORREO.EXAMPLE.COM', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50404', '08/09/2026', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50393', '10/02/2024', 'JORGE.SANTOS@CORREO.EXAMPLE.COM', 'Priorat joven x2', 'tinto', '38.00'),
('T-50035', '21/03/2024', 'LAURA.MORENO@EXAMPLE.ORG', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50386', '08/08/2024', '', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50090', '04/06/2026', 'pablo.sanchez@example.org', 'Priorat joven x1', 'tinto', '19.00'),
('T-50067', '22/05/2025', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50046', '09/06/2024', 'carmen.guerrero@example.org', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50074', '10/09/2024', 'Victor.lozano@example.org', 'Priorat joven x1', 'tinto', '19.00'),
('T-50260', '25/09/2024', 'Julia.moreno@example.net', 'Amontillado x2', 'generoso', '42.00'),
('T-50123', '11/08/2024', 'ALVARO.GOMEZ@EXAMPLE.COM', 'Rosado Cigales x2', 'rosado', '20.00'),
('T-50156', '20/07/2026', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50171', '24/11/2024', 'Nuria.mendez@mail.example.net', 'Rioja reserva x3', 'tinto', '66.00'),
('T-50270', '26/09/2025', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50311', '11/11/2026', '', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50403', '23/11/2025', '', 'Bierzo mencía x3', 'tinto', '45.00'),
('T-50498', '10/04/2026', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50255', '12/04/2025', '', 'Champagne brut x2', 'espumoso', '78.00'),
('T-50496', '25/05/2025', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50461', '25/11/2024', 'lucia.munoz2@mail.example.net', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50061', '07/03/2025', 'raquel.navarro@correo.example.com', 'Txakoli x1', 'blanco', '12.00'),
('T-50300', '12/09/2024', '', 'Ribera crianza x2', 'tinto', '32.00'),
('T-50001', '29/07/2025', 'jorge.ramos@example.net', 'Amontillado x3', 'generoso', '63.00'),
('T-50305', '07/08/2024', 'LAURA.GOMEZ@EXAMPLE.NET', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50027', '13/10/2026', '  irene.munoz@correo.example.com ', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50125', '14/05/2025', '  alvaro.gomez@example.com ', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50131', '14/10/2024', 'javier.gomez@example.org', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50002', '25/02/2026', '', 'Amontillado x3', 'generoso', '63.00'),
('T-50344', '02/06/2026', 'Mario.cortes@mail.example.net', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50119', '20/04/2025', 'diego.sanchez@example.com', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50009', '03/11/2025', '', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50257', '28/10/2026', '  elena.medina@example.net ', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50449', '10/11/2026', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50075', '25/02/2025', '', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50347', '16/07/2025', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50413', '23/01/2025', 'raquel.iglesias2@example.net', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50471', '12/05/2024', '  adrian.mendez@example.org ', 'Txakoli x1', 'blanco', '12.00'),
('T-50451', '23/02/2026', '', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50516', '21/08/2025', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50531', '31/08/2026', '', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50029', '11/06/2026', '  mario.garcia@mail.example.net ', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50433', '10/08/2026', 'Raquel.ramos@correo.example.com', 'Verdejo Rueda x3', 'blanco', '27.00'),
('T-50519', '02/06/2024', '', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50206', '23/08/2024', '', 'Godello x1', 'blanco', '17.00'),
('T-50204', '24/07/2025', '  ainhoa.molina@mail.example.net ', 'Albariño x2', 'blanco', '28.00'),
('T-50470', '16/02/2024', '', 'Toro roble x1', 'tinto', '13.00'),
('T-50453', '15/07/2024', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50371', '19/06/2025', '', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50494', '06/03/2025', '', 'Toro roble x3', 'tinto', '39.00'),
('T-50117', '19/11/2026', '', 'Fino de Jerez x2', 'generoso', '20.00'),
('T-50134', '16/12/2025', '', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50310', '10/06/2025', 'Sofia.santos@example.org', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50263', '15/05/2025', '', 'Godello x3', 'blanco', '51.00'),
('T-50113', '19/12/2025', 'SOFIA.LOPEZ@MAIL.EXAMPLE.NET', 'Fino de Jerez x2', 'generoso', '20.00'),
('T-50532', '13/03/2026', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50096', '21/09/2024', 'Jose.alvarez@example.org', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50149', '16/06/2025', 'RAQUEL.GIL@EXAMPLE.COM', 'Pedro Ximénez x2', 'generoso', '36.00'),
('T-50380', '18/12/2025', 'AINHOA.ROMERO@EXAMPLE.NET', 'Albariño x2', 'blanco', '28.00'),
('T-50357', '12/05/2024', 'Begona.serrano@example.org', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50466', '29/08/2025', 'Lucia.munoz2@mail.example.net', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50341', '14/08/2025', 'andres.serrano@example.org', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50520', '15/07/2026', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50082', '18/11/2025', 'martin.rubio@example.com', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50444', '09/10/2026', '  lucia.lopez@example.com ', 'Godello x1', 'blanco', '17.00'),
('T-50047', '29/01/2024', '', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50335', '09/02/2025', '', 'Txakoli x3', 'blanco', '36.00'),
('T-50072', '19/04/2024', '', 'Albariño x1', 'blanco', '14.00'),
('T-50235', '02/06/2026', 'daniel.santos@example.com', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50110', '28/10/2024', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50334', '05/02/2025', '', 'Albariño x1', 'blanco', '14.00'),
('T-50008', '09/02/2025', '', 'Godello x1', 'blanco', '17.00'),
('T-50306', '14/06/2025', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50510', '22/11/2026', '', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50428', '11/08/2026', '', 'Priorat joven x2', 'tinto', '38.00'),
('T-50269', '12/06/2025', '', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50165', '29/12/2025', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50405', '04/12/2024', '', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50180', '05/05/2026', '', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50509', '12/08/2024', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50010', '19/04/2024', '', 'Amontillado x2', 'generoso', '42.00'),
('T-50159', '24/09/2024', '', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50176', '04/06/2024', '', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50288', '13/02/2026', 'Victor.prieto@example.org', 'Godello x2', 'blanco', '34.00'),
('T-50033', '29/09/2024', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50443', '29/04/2025', 'LUCIA.LOPEZ@EXAMPLE.COM', 'Verdejo Rueda x3', 'blanco', '27.00'),
('T-50157', '11/03/2024', '  noelia.garrido@correo.example.com ', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50055', '13/07/2025', 'julia.munoz@example.org', 'Amontillado x1', 'generoso', '21.00'),
('T-50406', '06/02/2026', '  ivan.sanz@example.com ', 'Txakoli x2', 'blanco', '24.00'),
('T-50062', '28/03/2024', '', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50251', '12/01/2026', '', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50478', '16/10/2026', 'adrian.mendez@example.org', 'Albariño x1', 'blanco', '14.00'),
('T-50030', '10/05/2024', 'Jorge.mendez@correo.example.com', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50109', '03/06/2024', '  sofia.lopez@mail.example.net ', 'Amontillado x1', 'generoso', '21.00'),
('T-50198', '20/03/2025', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50353', '22/04/2024', 'pablo.calvo@mail.example.net', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50468', '07/03/2026', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50408', '20/10/2024', '', 'Rioja reserva x3', 'tinto', '66.00'),
('T-50369', '04/02/2024', '', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50220', '15/04/2024', 'JORGE.MARTINEZ@CORREO.EXAMPLE.COM', 'Albariño x3', 'blanco', '42.00'),
('T-50026', '26/07/2026', 'IRENE.MUNOZ@CORREO.EXAMPLE.COM', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50195', '11/09/2025', '', 'Amontillado x2', 'generoso', '42.00'),
('T-50230', '18/04/2024', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50419', '23/06/2025', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50366', '30/11/2026', 'oscar.marin@example.org', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50446', '10/06/2025', 'sergio.prieto@correo.example.com', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50208', '02/08/2025', 'ivan.lopez@example.org', 'Toro roble x3', 'tinto', '39.00'),
('T-50291', '29/10/2025', 'adrian.rubio@correo.example.com', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50261', '19/10/2024', 'julia.moreno@example.net', 'Amontillado x3', 'generoso', '63.00'),
('T-50028', '13/05/2026', 'MARIO.GARCIA@MAIL.EXAMPLE.NET', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50339', '02/10/2025', '', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50427', '07/07/2026', '', 'Albariño x3', 'blanco', '42.00'),
('T-50298', '21/02/2024', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50194', '01/11/2025', '', 'Albariño x1', 'blanco', '14.00'),
('T-50527', '12/03/2025', '', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50412', '18/10/2026', '', 'Albariño x1', 'blanco', '14.00'),
('T-50450', '18/11/2026', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50152', '02/12/2024', '', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50170', '22/11/2024', '', 'Rosado Cigales x2', 'rosado', '20.00'),
('T-50054', '14/05/2026', 'LUCIA.TORRES@EXAMPLE.COM', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50076', '21/03/2025', 'victor.lozano@example.org', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50351', '10/01/2026', 'Daniel.blanco@correo.example.com', 'Priorat joven x2', 'tinto', '38.00'),
('T-50424', '22/10/2026', 'Elena.medina2@correo.example.com', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50416', '03/02/2024', 'victor.munoz@correo.example.com', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50209', '25/08/2025', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50456', '03/05/2024', 'ELENA.MARTINEZ@EXAMPLE.NET', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50120', '12/06/2025', '', 'Fino de Jerez x2', 'generoso', '20.00'),
('T-50432', '26/11/2026', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50106', '13/09/2026', '  jorge.alvarez@example.net ', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50459', '08/12/2024', '', 'Bierzo mencía x3', 'tinto', '45.00'),
('T-50493', '05/02/2024', '  martin.lozano@example.com ', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50309', '17/03/2024', 'sofia.santos@example.org', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50397', '05/09/2024', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50135', '01/06/2026', 'JAVIER.GOMEZ@EXAMPLE.ORG', 'Priorat joven x1', 'tinto', '19.00'),
('T-50367', '17/05/2025', 'paula.moreno@correo.example.com', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50514', '15/09/2024', '', 'Albariño x1', 'blanco', '14.00'),
('T-50431', '23/09/2025', '  alba.rubio@mail.example.net ', 'Toro roble x3', 'tinto', '39.00'),
('T-50239', '19/03/2026', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50143', '28/11/2024', '  laura.molina@example.com ', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50290', '19/06/2024', 'adrian.rubio@correo.example.com', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50398', '02/10/2025', 'Begona.sanz@correo.example.com', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50483', '19/06/2024', '', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50313', '13/08/2024', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50232', '07/11/2024', 'DANIEL.SANTOS@EXAMPLE.COM', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50196', '06/05/2024', 'paula.fernandez@mail.example.net', 'Amontillado x2', 'generoso', '42.00'),
('T-50491', '05/07/2024', '', 'Albariño x1', 'blanco', '14.00'),
('T-50315', '30/10/2025', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50060', '26/04/2024', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50316', '15/02/2026', 'marta.romero@example.org', 'Rosado Cigales x2', 'rosado', '20.00'),
('T-50164', '11/12/2025', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50505', '03/11/2024', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50065', '29/11/2024', '', 'Toro roble x1', 'tinto', '13.00'),
('T-50508', '08/07/2025', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50488', '27/02/2025', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50328', '28/09/2025', '  elena.iglesias@example.net ', 'Godello x2', 'blanco', '34.00'),
('T-50128', '13/09/2024', '  ines.vazquez@example.net ', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50162', '22/07/2025', 'noelia.garrido@correo.example.com', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50272', '20/12/2025', 'noelia.nunez@mail.example.net', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50258', '16/07/2024', 'julia.moreno@example.net', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50182', '29/01/2026', '', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50068', '18/06/2025', 'NOELIA.ALVAREZ@MAIL.EXAMPLE.NET', 'Bierzo mencía x2', 'tinto', '30.00'),
('T-50179', '21/02/2025', '', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50381', '06/11/2024', '', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50013', '24/07/2025', 'IRENE.SANZ@EXAMPLE.NET', 'Toro roble x2', 'tinto', '26.00'),
('T-50448', '20/03/2025', 'lucia.castro@correo.example.com', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50245', '01/04/2025', '', 'Amontillado x2', 'generoso', '42.00'),
('T-50079', '12/08/2025', '', 'Txakoli x1', 'blanco', '12.00'),
('T-50472', '19/05/2024', '', 'Albariño x1', 'blanco', '14.00'),
('T-50138', '25/09/2025', 'CLAUDIA.CANO@MAIL.EXAMPLE.NET', 'Priorat joven x1', 'tinto', '19.00'),
('T-50175', '08/04/2025', '', 'Txakoli x3', 'blanco', '36.00'),
('T-50323', '14/03/2024', '', 'Txakoli x1', 'blanco', '12.00'),
('T-50229', '22/09/2024', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50034', '20/10/2026', 'oscar.marin@example.com', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50092', '25/08/2026', '', 'Toro roble x1', 'tinto', '13.00'),
('T-50452', '05/04/2024', 'Noelia.munoz@example.com', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50142', '10/05/2025', 'ainhoa.serrano@example.com', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50185', '09/11/2026', 'hugo.gomez@example.net', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50297', '25/05/2026', '  ines.blanco@mail.example.net ', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50307', '30/09/2026', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50139', '29/09/2024', 'Ainhoa.serrano@example.com', 'Priorat joven x1', 'tinto', '19.00'),
('T-50181', '28/09/2026', '', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50262', '15/09/2024', 'Jose.blanco@example.net', 'Albariño x3', 'blanco', '42.00'),
('T-50374', '09/01/2025', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50059', '30/10/2026', 'RAQUEL.MOLINA@CORREO.EXAMPLE.COM', 'Cava brut nature x2', 'espumoso', '22.00'),
('T-50205', '06/04/2024', 'noelia.medina@mail.example.net', 'Albariño x3', 'blanco', '42.00'),
('T-50189', '10/06/2025', '', 'Pedro Ximénez x1', 'generoso', '18.00');
insert into source_store_tickets (ticket_id, sold_at, customer_email, product, wine_style, amount_eur) values
('T-50036', '05/09/2024', 'LAURA.MORENO@EXAMPLE.ORG', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50282', '30/08/2025', '', 'Godello x3', 'blanco', '51.00'),
('T-50426', '04/03/2025', '', 'Albariño x3', 'blanco', '42.00'),
('T-50145', '10/04/2025', 'Laura.molina@example.com', 'Rosado Cigales x2', 'rosado', '20.00'),
('T-50210', '15/05/2026', '  andres.medina@mail.example.net ', 'Corpinnat reserva x2', 'espumoso', '48.00'),
('T-50037', '07/07/2025', 'laura.moreno@example.org', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50361', '17/12/2024', '', 'Pedro Ximénez x2', 'generoso', '36.00'),
('T-50439', '19/10/2025', 'tomas.sanchez@example.com', 'Rioja reserva x3', 'tinto', '66.00'),
('T-50247', '07/06/2025', 'ALBA.CANO@CORREO.EXAMPLE.COM', 'Priorat joven x2', 'tinto', '38.00'),
('T-50100', '10/07/2026', 'marta.vazquez@mail.example.net', 'Txakoli x1', 'blanco', '12.00'),
('T-50317', '08/10/2026', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50051', '09/06/2024', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50265', '01/06/2024', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50080', '15/09/2024', 'Martin.rubio@example.com', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50296', '10/03/2026', '', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50066', '02/03/2025', 'Noelia.alvarez@mail.example.net', 'Bierzo mencía x1', 'tinto', '15.00'),
('T-50207', '06/08/2025', '', 'Godello x3', 'blanco', '51.00'),
('T-50284', '09/08/2024', '', 'Albariño x3', 'blanco', '42.00'),
('T-50099', '30/11/2025', 'marta.vazquez@mail.example.net', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50500', '10/05/2025', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50277', '26/10/2026', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50383', '02/05/2025', '', 'Ribera crianza x3', 'tinto', '48.00'),
('T-50015', '06/08/2024', 'tomas.guerrero@example.org', 'Amontillado x1', 'generoso', '21.00'),
('T-50193', '16/10/2024', 'MARIA.CORTES@EXAMPLE.NET', 'Godello x2', 'blanco', '34.00'),
('T-50477', '16/10/2025', 'ADRIAN.MENDEZ@EXAMPLE.ORG', 'Godello x1', 'blanco', '17.00'),
('T-50294', '03/09/2026', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50144', '23/12/2024', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50155', '07/05/2026', '  andres.calvo@example.com ', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50063', '20/04/2024', 'Noelia.alvarez@mail.example.net', 'Rioja reserva x1', 'tinto', '22.00'),
('T-50356', '16/03/2024', '', 'Godello x1', 'blanco', '17.00'),
('T-50364', '10/06/2026', '', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50166', '01/03/2026', 'noelia.garrido@correo.example.com', 'Amontillado x1', 'generoso', '21.00'),
('T-50343', '05/09/2024', '', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50011', '19/09/2024', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50248', '06/03/2024', 'RUBEN.GOMEZ@EXAMPLE.ORG', 'Albariño x1', 'blanco', '14.00'),
('T-50022', '30/06/2024', 'Irene.munoz@correo.example.com', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50484', '02/03/2025', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50053', '27/09/2025', 'lucia.torres@example.com', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50087', '04/08/2024', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50399', '05/05/2026', 'Begona.sanz@correo.example.com', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50283', '23/10/2026', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50390', '10/06/2025', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50024', '17/05/2026', 'Irene.munoz@correo.example.com', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50304', '28/03/2024', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50003', '27/10/2026', 'Jorge.ramos@example.net', 'Txakoli x2', 'blanco', '24.00'),
('T-50168', '30/11/2024', 'TOMAS.MUNOZ@MAIL.EXAMPLE.NET', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50420', '07/11/2025', '', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50133', '06/01/2025', '  javier.gomez@example.org ', 'Toro roble x1', 'tinto', '13.00'),
('T-50367', '17/05/2025', 'paula.moreno@correo.example.com', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50039', '15/10/2026', 'nuria.marin@mail.example.net', 'Bierzo mencía x3', 'tinto', '45.00'),
('T-50389', '19/05/2024', 'ADRIAN.NUNEZ@EXAMPLE.ORG', 'Fino de Jerez x3', 'generoso', '30.00'),
('T-50111', '10/02/2025', 'sofia.lopez@mail.example.net', 'Amontillado x3', 'generoso', '63.00'),
('T-50105', '12/10/2025', 'Jorge.alvarez@example.net', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50007', '27/02/2025', 'Victor.lozano@correo.example.com', 'Godello x1', 'blanco', '17.00'),
('T-50330', '06/04/2026', '', 'Albariño x1', 'blanco', '14.00'),
('T-50031', '06/10/2024', 'jorge.mendez@correo.example.com', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50192', '27/03/2024', 'maria.cortes@example.net', 'Godello x3', 'blanco', '51.00'),
('T-50238', '12/09/2024', '', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50264', '29/10/2025', 'Jose.blanco@example.net', 'Priorat joven x1', 'tinto', '19.00'),
('T-50469', '30/09/2026', 'LUCIA.MUNOZ2@MAIL.EXAMPLE.NET', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50006', '22/11/2024', 'victor.lozano@correo.example.com', 'Txakoli x1', 'blanco', '12.00'),
('T-50332', '29/10/2026', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50202', '14/03/2024', 'ainhoa.molina@mail.example.net', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50224', '03/09/2024', '', 'Godello x3', 'blanco', '51.00'),
('T-50197', '11/10/2024', 'paula.fernandez@mail.example.net', 'Txakoli x1', 'blanco', '12.00'),
('T-50094', '02/08/2025', 'HUGO.LOZANO@EXAMPLE.NET', 'Godello x1', 'blanco', '17.00'),
('T-50354', '21/05/2026', '', 'Amontillado x2', 'generoso', '42.00'),
('T-50004', '16/11/2026', 'jorge.ramos@example.net', 'Amontillado x2', 'generoso', '42.00'),
('T-50526', '19/11/2024', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50333', '10/05/2024', 'noelia.medina2@example.net', 'Godello x1', 'blanco', '17.00'),
('T-50222', '07/03/2026', '', 'Godello x1', 'blanco', '17.00'),
('T-50042', '20/06/2025', 'RAQUEL.IGLESIAS@MAIL.EXAMPLE.NET', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50051', '09/06/2024', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50226', '02/01/2026', '', 'Godello x2', 'blanco', '34.00'),
('T-50098', '05/03/2024', 'Marta.vazquez@mail.example.net', 'Godello x2', 'blanco', '34.00'),
('T-50078', '22/10/2026', 'VICTOR.LOZANO@EXAMPLE.ORG', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50161', '08/04/2025', '', 'Ribera crianza x2', 'tinto', '32.00'),
('T-50132', '16/10/2024', '', 'Toro roble x1', 'tinto', '13.00'),
('T-50312', '09/07/2024', '  marta.romero@example.org ', 'Txakoli x1', 'blanco', '12.00'),
('T-50236', '06/10/2026', '  daniel.santos@example.com ', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50020', '08/10/2025', '', 'Cava brut nature x3', 'espumoso', '33.00'),
('T-50522', '30/06/2024', '', 'Toro roble x1', 'tinto', '13.00'),
('T-50045', '21/05/2025', '', 'Rioja reserva x2', 'tinto', '44.00'),
('T-50368', '20/11/2025', '  paula.moreno@correo.example.com ', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50497', '15/09/2025', '', 'Rioja reserva x1', 'tinto', '22.00'),
('T-50504', '05/03/2026', '', 'Rioja reserva x1', 'tinto', '22.00'),
('T-50495', '23/04/2026', '', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50319', '15/09/2024', '', 'Rosado de Navarra x3', 'rosado', '27.00'),
('T-50436', '26/04/2024', 'tomas.sanchez@example.com', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50409', '04/02/2024', 'MARTA.MUNOZ@EXAMPLE.COM', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50499', '20/05/2026', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50050', '05/07/2024', 'Victor.navarro@example.com', 'Toro roble x2', 'tinto', '26.00'),
('T-50038', '12/04/2026', '', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50141', '17/04/2025', 'ainhoa.serrano@example.com', 'Rioja reserva x2', 'tinto', '44.00'),
('T-50253', '02/08/2024', '', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50081', '12/11/2025', '', 'Priorat joven x3', 'tinto', '57.00'),
('T-50122', '18/05/2024', '', 'Rosado Cigales x2', 'rosado', '20.00'),
('T-50240', '31/03/2026', 'Inigo.castro@example.net', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50227', '08/11/2025', '', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50379', '06/10/2025', 'Ainhoa.romero@example.net', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50342', '06/09/2025', 'andres.serrano@example.org', 'Ribera crianza x1', 'tinto', '16.00'),
('T-50127', '26/10/2026', '', 'Txakoli x1', 'blanco', '12.00'),
('T-50475', '23/01/2025', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50057', '08/08/2024', '', 'Pedro Ximénez x3', 'generoso', '54.00'),
('T-50091', '04/08/2026', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50279', '26/09/2024', 'rocio.munoz@example.net', 'Godello x2', 'blanco', '34.00'),
('T-50512', '29/07/2024', '', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50320', '07/09/2024', 'alba.marin@correo.example.com', 'Godello x3', 'blanco', '51.00'),
('T-50089', '26/07/2026', '', 'Albariño x1', 'blanco', '14.00'),
('T-50151', '18/09/2024', '', 'Corpinnat reserva x3', 'espumoso', '72.00'),
('T-50287', '19/09/2025', 'victor.prieto@example.org', 'Corpinnat reserva x1', 'espumoso', '24.00'),
('T-50191', '20/10/2024', '', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50329', '21/12/2025', '  elena.iglesias@example.net ', 'Txakoli x1', 'blanco', '12.00'),
('T-50275', '30/12/2024', 'irene.alvarez@example.org', 'Rosado Cigales x3', 'rosado', '30.00'),
('T-50129', '14/02/2025', 'ines.vazquez@example.net', 'Rosado Cigales x1', 'rosado', '10.00'),
('T-50228', '17/04/2024', 'sergio.sanchez@correo.example.com', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50070', '21/09/2026', 'Noelia.alvarez@mail.example.net', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50077', '07/08/2026', 'victor.lozano@example.org', 'Txakoli x3', 'blanco', '36.00'),
('T-50018', '27/06/2025', 'TOMAS.GUERRERO@EXAMPLE.ORG', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50521', '18/07/2026', '', 'Priorat joven x1', 'tinto', '19.00'),
('T-50358', '13/01/2025', 'begona.serrano@example.org', 'Cava brut nature x1', 'espumoso', '11.00'),
('T-50103', '10/04/2025', 'marta.dominguez@mail.example.net', 'Albariño x1', 'blanco', '14.00'),
('T-50440', '11/10/2024', 'ana.lopez@mail.example.net', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50178', '14/01/2025', '', 'Txakoli x1', 'blanco', '12.00'),
('T-50340', '25/06/2024', '  andres.serrano@example.org ', 'Rioja reserva x1', 'tinto', '22.00'),
('T-50041', '20/12/2025', '', 'Pedro Ximénez x1', 'generoso', '18.00'),
('T-50084', '25/09/2024', '', 'Toro roble x2', 'tinto', '26.00'),
('T-50528', '24/04/2026', '', 'Amontillado x1', 'generoso', '21.00'),
('T-50273', '23/11/2025', 'Claudia.romero@example.com', 'Fino de Jerez x2', 'generoso', '20.00'),
('T-50473', '31/07/2024', 'Adrian.mendez@example.org', 'Verdejo Rueda x2', 'blanco', '18.00'),
('T-50375', '26/01/2025', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50318', '28/06/2024', '  elena.munoz@example.net ', 'Rosado de Navarra x1', 'rosado', '9.00'),
('T-50377', '29/01/2025', 'ainhoa.romero@example.net', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50525', '31/03/2025', '', 'Fino de Jerez x1', 'generoso', '10.00'),
('T-50490', '13/01/2024', '  andres.perez@example.net ', 'Champagne brut x1', 'espumoso', '39.00'),
('T-50188', '16/07/2024', 'Ainhoa.romero@example.org', 'Priorat joven x1', 'tinto', '19.00'),
('T-50479', '21/02/2025', '', 'Champagne brut x3', 'espumoso', '117.00'),
('T-50442', '13/07/2024', '', 'Verdejo Rueda x1', 'blanco', '9.00'),
('T-50040', '24/02/2024', 'ADRIAN.CASTRO@CORREO.EXAMPLE.COM', 'Amontillado x3', 'generoso', '63.00'),
('T-50460', '10/12/2025', 'PAULA.GOMEZ@CORREO.EXAMPLE.COM', 'Rosado de Navarra x2', 'rosado', '18.00'),
('T-50246', '26/07/2024', 'ALBA.CANO@CORREO.EXAMPLE.COM', 'Albariño x3', 'blanco', '42.00');
-- source_store_tickets: 541 filas

truncate source_tasting_signups restart identity cascade;
insert into source_tasting_signups (signup_id, full_name, mobile, city, tasting, signed_up_on, whatsapp_ok) values
('C-0086', 'Nuria Sanz Torres', '675-668-664', 'Madrid', 'Maridaje con quesos', '13/04/2026', 'N'),
('C-0091', 'Raquel Guerrero Moreno', '0034694254194', 'Majadahonda', 'Cata de Riberas', '13/12/2024', 'S'),
('C-0159', 'Inés Iglesias Muñoz', '(684) 916 872', 'Tres Cantos', 'Jerez para principiantes', '03/10/2024', 'S'),
('C-0189', 'Iván Martínez Fernández', '610254798', 'Alcobendas', 'Cata de Riberas', '28/11/2025', 'S'),
('C-0109', 'rubén martínez ortiz', '0034648565495', 'Las Rozas', 'Cata de blancos atlánticos', '24/09/2025', 'S'),
('C-0087', 'Nuria Sanz Torres', '675-668-664', 'Madrid', 'Jerez para principiantes', '05/01/2025', 'N'),
('C-0124', 'María Torres Martínez', '676622829', 'Madrid', 'Jerez para principiantes', '01/06/2025', 'S'),
('C-0101', 'Ainhoa López Castillo', '0034668829745', 'Madrid', 'Jerez para principiantes', '22/07/2025', 'S'),
('C-0132', 'Inés Blanco Álvarez', '631790738', 'Leganés', 'Vinos naturales', '07/02/2026', 'N'),
('C-0134', 'María Castro Navarro', '614-486-549', 'Alcobendas', 'Maridaje con quesos', '10/11/2024', 'S'),
('C-0175', 'Ana  López Gil', '673-515-637', 'Madrid', 'Cata de blancos atlánticos', '08/11/2026', 'N'),
('C-0194', 'martín lozano muñoz', '0034685374587', 'Madrid', 'Cata de Riberas', '13/01/2024', 'N'),
('C-0187', 'diego domínguez ramos', '+34 646 496 479', 'Majadahonda', 'Cata de blancos atlánticos', '18/11/2024', 'N'),
('C-0107', 'Javier Gómez García', '+34 621 935 392', 'Majadahonda', 'Cata de Riberas', '18/04/2026', 'N'),
('C-0066', 'Nuria Méndez López', '647 92 13 52', 'Getafe', 'Burbujas para Navidad', '26/01/2024', 'S'),
('C-0090', 'Raquel  Guerrero Moreno', '0034694254194', 'Majadahonda', 'Vinos naturales', '09/12/2025', 'S'),
('C-0110', 'raquel muñoz ortiz', '688332144', 'Pozuelo', 'Jerez para principiantes', '12/08/2026', 'N'),
('C-0006', 'Irene Sanz Castillo', '', 'Alcobendas', 'Cata de blancos atlánticos', '08/02/2025', 'N'),
('C-0073', 'Begona Ruiz Castro', '650 62 97 93', 'Alcobendas', 'Maridaje con quesos', '18/03/2024', 'N'),
('C-0180', 'Nuria Lozano Mendez', '0034614030888', 'Leganés', 'Cata de Riberas', '31/08/2025', 'N'),
('C-0172', 'Sofia Ramos Martinez', '691-223-202', 'Las Rozas', 'Burbujas para Navidad', '09/01/2026', 'S'),
('C-0128', 'Adrián Rubio Pérez', '638-930-371', 'Madrid', 'Cata de Riberas', '27/03/2025', 'N'),
('C-0078', 'IRENE GUERRERO GIL', '686 60 35 35', 'Tres Cantos', 'Jerez para principiantes', '01/01/2025', 'S'),
('C-0099', 'Adrián Sánchez Ramos', '0034638025725', 'Tres Cantos', 'Cata de blancos atlánticos', '22/09/2025', 'N'),
('C-0071', 'ÍÑIGO SANTOS GARRIDO', '', 'Majadahonda', 'Jerez para principiantes', '15/10/2025', 'N'),
('C-0096', 'Lucía Prieto Martínez', '671 37 39 75', 'Alcobendas', 'Cata de blancos atlánticos', '23/11/2025', 'N'),
('C-0070', 'Inigo Santos Garrido', '663-539-010', 'Majadahonda', 'Jerez para principiantes', '10/05/2024', 'N'),
('C-0032', 'Alba Garrido Santos', '+34 644 307 907', 'Getafe', 'Cata de blancos atlánticos', '11/03/2025', 'N'),
('C-0162', 'Ivan Sanz Cortes', '(699) 991 776', 'Getafe', 'Maridaje con quesos', '14/03/2026', 'S'),
('C-0193', 'Andrés Pérez Garrido', '602639534', 'Majadahonda', 'Maridaje con quesos', '15/10/2025', 'S'),
('C-0102', 'Álvaro Domínguez Pérez', '640 18 63 40', 'Alcobendas', 'Burbujas para Navidad', '07/08/2025', 'S'),
('C-0026', 'josé garcía méndez', '677 26 74 55', 'Madrid', 'Jerez para principiantes', '03/11/2024', 'S'),
('C-0186', 'Carmen Molina Ortiz', '655 44 84 39', 'Tres Cantos', 'Jerez para principiantes', '07/08/2024', 'S'),
('C-0031', 'ALBA GARRIDO SANTOS', '0034644307907', 'Getafe', 'Jerez para principiantes', '27/07/2025', 'N'),
('C-0092', 'Lucía Calvo Domínguez', '680 99 34 34', 'Leganés', 'Jerez para principiantes', '04/06/2024', 'S'),
('C-0153', 'Adrian Nunez Lozano', '680 45 05 21', 'Getafe', 'Cata de Riberas', '01/10/2025', 'S'),
('C-0165', 'marta muñoz romero', '(695) 069 296', 'Las Rozas', 'Maridaje con quesos', '14/09/2024', 'S'),
('C-0120', 'alba blanco sanz', '(624) 993 433', 'Leganés', 'Maridaje con quesos', '18/01/2026', 'S'),
('C-0050', 'Jorge Ramos Ramos', '0034624041831', 'Las Rozas', 'Cata de Riberas', '16/01/2026', 'N'),
('C-0141', 'tomás gómez ruiz', '637356490', 'Getafe', 'Cata de Riberas', '12/06/2024', 'N'),
('C-0190', 'María Álvarez García', '+34 665 799 607', 'Majadahonda', 'Burbujas para Navidad', '22/09/2026', 'N'),
('C-0028', 'Sofía  Méndez Castro', '+34 619 755 367', 'Getafe', 'Burbujas para Navidad', '12/02/2026', 'N'),
('C-0191', '0034602639534', '', 'Majadahonda', 'Vinos naturales', '02/10/2025', 'S'),
('C-0072', 'Íñigo Santos Garrido', '(663) 539 010', 'Majadahonda', 'Cata de Riberas', '27/01/2024', 'N'),
('C-0057', 'Nuria  Álvarez Prieto', '649045478', 'Alcobendas', 'Cata de Riberas', '15/01/2025', 'N'),
('C-0151', 'óscar marín ortiz', '624078220', 'Madrid', 'Burbujas para Navidad', '15/01/2024', 'N'),
('C-0169', 'Pablo  Vázquez Navarro', '+34 625 513 978', 'Leganés', 'Vinos naturales', '20/11/2024', 'N'),
('C-0111', 'laura blanco gómez', '0034637868331', 'Getafe', 'Burbujas para Navidad', '28/12/2024', 'N'),
('C-0150', 'irene domínguez domínguez', '633 03 46 70', 'Pozuelo', 'Vinos naturales', '21/09/2024', 'S'),
('C-0100', 'Javier  Sanz Cortés', '+34 639 313 283', 'Tres Cantos', 'Cata de Riberas', '10/08/2025', 'S'),
('C-0114', 'Daniel Marín Ruiz', '(676) 389 307', 'Pozuelo', 'Burbujas para Navidad', '15/03/2024', 'S'),
('C-0034', 'Mario Calvo Calvo', '630237701', 'Madrid', 'Maridaje con quesos', '07/02/2026', 'S'),
('C-0041', 'Jose Sanz Prieto', '+34 619 002 024', 'Pozuelo', 'Vinos naturales', '22/01/2024', 'N'),
('C-0075', 'ROCÍO RUIZ CORTÉS', '(613) 855 353', 'Getafe', 'Vinos naturales', '12/12/2024', 'S'),
('C-0062', 'BEGOÑA NAVARRO ROMERO', '', 'Majadahonda', 'Burbujas para Navidad', '11/10/2024', 'S'),
('C-0017', 'Raquel Prieto Domínguez', '0034669245525', 'Majadahonda', 'Maridaje con quesos', '01/03/2026', 'S'),
('C-0115', 'Daniel Marín Ruiz', '', 'Pozuelo', 'Cata de Riberas', '28/09/2024', 'S'),
('C-0054', 'Daniel  Ramos Guerrero', '0034620389928', 'Madrid', 'Cata de Riberas', '17/06/2025', 'S'),
('C-0122', 'Noelia Ramos Marín', '606659253', 'Alcobendas', 'Cata de Riberas', '30/01/2026', 'S'),
('C-0094', 'Iván López Sánchez', '635 99 26 58', 'Las Rozas', 'Vinos naturales', '05/01/2025', 'N'),
('C-0001', 'MARTA MEDINA GÓMEZ', '(626) 259 244', 'Alcobendas', 'Cata de Riberas', '19/08/2025', 'S'),
('C-0161', 'IRENE DOMÍNGUEZ RUIZ', '0034652478809', 'Leganés', 'Cata de Riberas', '28/09/2024', 'N'),
('C-0022', 'Alba Lozano García', '605-342-754', 'Getafe', 'Cata de blancos atlánticos', '01/10/2024', 'N'),
('C-0108', 'Rubén  Martínez Ortiz', '(648) 565 495', 'Las Rozas', 'Vinos naturales', '06/06/2026', 'S'),
('C-0027', 'Jose Garcia Mendez', '677 26 74 55', 'Madrid', 'Burbujas para Navidad', '08/11/2025', 'S'),
('C-0146', 'María Fernández Cortés', '0034664415954', 'Leganés', 'Cata de blancos atlánticos', '14/03/2026', 'N'),
('C-0171', 'Laura Marín Díaz', '+34 662 680 258', 'Pozuelo', 'Maridaje con quesos', '14/06/2024', 'S'),
('C-0139', 'Tomas Gomez Ruiz', '637-356-490', 'Getafe', 'Jerez para principiantes', '12/12/2024', 'N'),
('C-0007', 'Irene Sanz Castillo', '0034665774559', 'Alcobendas', 'Jerez para principiantes', '22/08/2026', 'N'),
('C-0176', 'Ana López Gil', '+34 673 515 637', 'Madrid', 'Burbujas para Navidad', '15/06/2025', 'N'),
('C-0098', 'adrián sánchez ramos', '0034638025725', 'Tres Cantos', 'Maridaje con quesos', '06/03/2024', 'N'),
('C-0183', 'Adrián Méndez Calvo', '665 63 81 09', 'Getafe', 'Cata de Riberas', '26/04/2026', 'S'),
('C-0052', 'NOELIA NÚÑEZ DÍAZ', '+34 635 343 460', 'Alcobendas', 'Cata de Riberas', '14/04/2026', 'S'),
('C-0125', 'ROCÍO MUÑOZ GARRIDO', '+34 686 540 689', 'Leganés', 'Cata de blancos atlánticos', '03/10/2026', 'N'),
('C-0002', 'Jorge  Ramos Castro', '680372422', 'Leganés', 'Cata de blancos atlánticos', '28/08/2024', 'S'),
('C-0170', 'laura marín díaz', '662680258', 'Pozuelo', 'Cata de Riberas', '19/02/2025', 'S'),
('C-0118', 'julia moreno lozano', '647 53 50 31', 'Leganés', 'Cata de blancos atlánticos', '28/01/2026', 'S'),
('C-0188', 'IVÁN MARTÍNEZ FERNÁNDEZ', '+34 610 254 798', 'Alcobendas', 'Cata de blancos atlánticos', '06/08/2024', 'S'),
('C-0053', 'Daniel Ramos Guerrero', '(620) 389 928', 'Madrid', 'Maridaje con quesos', '27/02/2025', 'S'),
('C-0135', 'Iván Núñez Cano', '693 12 87 03', 'Leganés', 'Cata de blancos atlánticos', '17/12/2024', 'S'),
('C-0106', 'Martin Diaz Mendez', '0034628331801', 'Pozuelo', 'Cata de Riberas', '16/09/2024', 'N'),
('C-0142', '+34 610 249 200', '', 'Leganés', 'Jerez para principiantes', '17/06/2024', 'N'),
('C-0059', 'Alvaro Cano Navarro', '0034674692068', 'Madrid', 'Burbujas para Navidad', '22/11/2025', 'N'),
('C-0085', 'Marta Torres Castro', '(645) 640 180', 'Tres Cantos', 'Cata de Riberas', '31/10/2026', 'S'),
('C-0136', 'Hugo Sanchez Rubio', '0034632859396', 'Getafe', 'Jerez para principiantes', '29/09/2026', 'S'),
('C-0046', 'SOFÍA MEDINA MARÍN', '(688) 319 996', 'Alcobendas', 'Jerez para principiantes', '01/03/2025', 'S'),
('C-0104', '639 93 34 85', '', 'Leganés', 'Cata de blancos atlánticos', '24/07/2024', 'S'),
('C-0051', '+34 635 343 460', '', 'Alcobendas', 'Burbujas para Navidad', '13/09/2024', 'S'),
('C-0178', 'Lucía  López Santos', '624 31 61 78', 'Alcobendas', 'Maridaje con quesos', '10/05/2026', 'N'),
('C-0016', 'RAQUEL PRIETO DOMÍNGUEZ', '+34 669 245 525', 'Majadahonda', 'Cata de Riberas', '26/06/2026', 'S'),
('C-0167', 'Marta Muñoz Romero', '695 06 92 96', 'Las Rozas', 'Cata de Riberas', '13/08/2024', 'S'),
('C-0048', 'CARMEN ORTIZ MEDINA', '(664) 851 745', 'Tres Cantos', 'Vinos naturales', '25/09/2025', 'S'),
('C-0112', 'Mario  Núñez Gil', '643 30 28 49', 'Las Rozas', 'Burbujas para Navidad', '12/09/2026', 'S'),
('C-0133', 'Inés  Blanco Álvarez', '(631) 790 738', 'Leganés', 'Cata de Riberas', '25/10/2026', 'N'),
('C-0055', 'HUGO SANTOS MORENO', '642 43 47 31', 'Pozuelo', 'Cata de blancos atlánticos', '22/11/2024', 'N'),
('C-0060', 'Andrés  Calvo Guerrero', '', 'Alcobendas', 'Cata de blancos atlánticos', '18/08/2025', 'N'),
('C-0083', 'LUCÍA MARTÍNEZ SANZ', '659 31 86 58', 'Leganés', 'Cata de blancos atlánticos', '08/08/2026', 'S'),
('C-0123', '0034626417092', '', 'Getafe', 'Cata de blancos atlánticos', '19/06/2026', 'N'),
('C-0182', 'LUCÍA MUÑOZ ORTIZ', '679-358-129', 'Pozuelo', 'Cata de Riberas', '24/04/2024', 'S'),
('C-0004', 'Martín  Ramos Ramos', '622-000-288', 'Alcobendas', 'Cata de Riberas', '02/03/2025', 'S'),
('C-0119', 'julia moreno lozano', '647535031', 'Leganés', 'Jerez para principiantes', '10/01/2025', 'S'),
('C-0061', 'Begona Navarro Romero', '621 66 11 41', 'Majadahonda', 'Burbujas para Navidad', '26/10/2024', 'S'),
('C-0143', 'elena iglesias álvarez', '+34 610 249 200', 'Leganés', 'Jerez para principiantes', '22/01/2026', 'N'),
('C-0145', 'MARÍA FERNÁNDEZ CORTÉS', '+34 664 415 954', 'Leganés', 'Maridaje con quesos', '22/05/2025', 'N'),
('C-0068', 'María  Ramos Castillo', '+34 625 980 681', 'Getafe', 'Cata de Riberas', '09/08/2025', 'S'),
('C-0011', 'jorge méndez muñoz', '686840772', 'Leganés', 'Vinos naturales', '17/03/2024', 'S'),
('C-0149', '(633) 034 670', '', 'Pozuelo', 'Burbujas para Navidad', '12/02/2025', 'S'),
('C-0074', 'lucía serrano iglesias', '647330298', 'Alcobendas', 'Vinos naturales', '10/07/2024', 'S'),
('C-0010', 'Irene Muñoz Santos', '0034633906977', 'Tres Cantos', 'Jerez para principiantes', '16/12/2024', 'N'),
('C-0113', 'Adrián Garrido Fernández', '695373159', 'Getafe', 'Cata de blancos atlánticos', '09/09/2025', 'S'),
('C-0131', 'begoña castillo pérez', '636-107-974', 'Pozuelo', 'Burbujas para Navidad', '02/10/2024', 'S'),
('C-0192', 'Andrés Pérez Garrido', '0034602639534', 'Majadahonda', 'Vinos naturales', '21/04/2026', 'S'),
('C-0043', 'Diego  Sánchez Iglesias', '+34 613 824 132', 'Getafe', 'Cata de Riberas', '27/06/2025', 'S'),
('C-0005', 'ÓSCAR ÁLVAREZ GARRIDO', '+34 624 750 154', 'Tres Cantos', 'Jerez para principiantes', '05/01/2025', 'S'),
('C-0065', 'Óscar Martínez Cano', '690-668-276', 'Madrid', 'Maridaje con quesos', '21/07/2025', 'N'),
('C-0097', 'adrián sánchez ramos', '+34 638 025 725', 'Tres Cantos', 'Vinos naturales', '27/11/2025', 'N'),
('C-0138', 'Elena  Muñoz Domínguez', '675-971-141', 'Madrid', 'Cata de blancos atlánticos', '09/02/2024', 'S'),
('C-0147', 'óscar blanco ramos', '603 14 57 17', 'Alcobendas', 'Vinos naturales', '30/09/2025', 'N'),
('C-0009', 'María  Cortés Muñoz', '675-279-837', 'Pozuelo', 'Burbujas para Navidad', '20/05/2025', 'S'),
('C-0148', 'Irene Domínguez Domínguez', '633 03 46 70', 'Pozuelo', 'Jerez para principiantes', '25/06/2025', 'S'),
('C-0049', 'Carmen Ortiz Medina', '0034664851745', 'Tres Cantos', 'Jerez para principiantes', '26/01/2026', 'S'),
('C-0164', 'Daniel Martinez Prieto', '686639741', 'Pozuelo', 'Maridaje con quesos', '27/11/2026', 'S'),
('C-0084', 'Lucia Martinez Sanz', '0034659318658', 'Leganés', 'Maridaje con quesos', '03/10/2026', 'S'),
('C-0044', 'Diego Sánchez Iglesias', '0034613824132', 'Getafe', 'Cata de Riberas', '22/10/2024', 'S'),
('C-0038', 'Jorge Álvarez Garrido', '(644) 964 141', 'Leganés', 'Maridaje con quesos', '04/05/2026', 'S'),
('C-0020', 'SERGIO NAVARRO DOMÍNGUEZ', '(690) 891 321', 'Tres Cantos', 'Vinos naturales', '15/08/2025', 'N'),
('C-0195', 'Martín Lozano Muñoz', '+34 685 374 587', 'Madrid', 'Burbujas para Navidad', '16/01/2026', 'N'),
('C-0140', '637-356-490', '', 'Getafe', 'Maridaje con quesos', '16/05/2024', 'N'),
('C-0163', 'NURIA MORENO RUBIO', '607257568', 'Alcobendas', 'Vinos naturales', '16/05/2026', 'N'),
('C-0179', 'Adrián  Castro Díaz', '0034659866840', 'Madrid', 'Burbujas para Navidad', '20/03/2024', 'S'),
('C-0105', 'jorge martínez castillo', '+34 639 933 485', 'Leganés', 'Maridaje con quesos', '20/01/2025', 'S'),
('C-0067', 'Nuria Méndez López', '647-921-352', 'Getafe', 'Burbujas para Navidad', '09/08/2026', 'S'),
('C-0069', 'maría ramos castillo', '(625) 980 681', 'Getafe', 'Cata de Riberas', '31/12/2024', 'S'),
('C-0160', 'Inés  Iglesias Muñoz', '(684) 916 872', 'Tres Cantos', 'Burbujas para Navidad', '03/06/2025', 'S'),
('C-0137', 'Hugo Sánchez Rubio', '632-859-396', 'Getafe', 'Cata de blancos atlánticos', '22/10/2026', 'S'),
('C-0093', 'Nuria Ramos Medina', '687030164', 'Las Rozas', 'Jerez para principiantes', '05/10/2024', 'S'),
('C-0184', 'Daniel Calvo Álvarez', '(681) 419 800', 'Getafe', 'Cata de blancos atlánticos', '19/08/2025', 'N'),
('C-0013', 'ana prieto castro', '631029351', 'Madrid', 'Vinos naturales', '13/08/2026', 'N'),
('C-0152', 'Ramón Ortiz Torres', '611097449', 'Pozuelo', 'Cata de blancos atlánticos', '07/02/2025', 'N'),
('C-0008', 'Irene  Sanz Castillo', '0034665774559', 'Alcobendas', 'Burbujas para Navidad', '22/08/2024', 'N'),
('C-0181', 'iván álvarez cortés', '(658) 466 921', 'Alcobendas', 'Vinos naturales', '23/09/2025', 'N'),
('C-0121', 'Noelia  Ramos Marín', '0034606659253', 'Alcobendas', 'Cata de Riberas', '03/08/2026', 'S'),
('C-0144', 'maría fernández cortés', '664-415-954', 'Leganés', 'Burbujas para Navidad', '29/05/2025', 'N'),
('C-0021', 'ÁLVARO SÁNCHEZ PÉREZ', '600 84 48 48', 'Las Rozas', 'Cata de blancos atlánticos', '04/04/2025', 'N'),
('C-0127', 'claudia castillo blanco', '678 76 98 67', 'Tres Cantos', 'Maridaje con quesos', '06/04/2024', 'N'),
('C-0042', 'JOSÉ SANZ PRIETO', '+34 619 002 024', 'Pozuelo', 'Jerez para principiantes', '19/07/2024', 'N'),
('C-0095', 'lucía prieto martínez', '671373975', 'Alcobendas', 'Cata de Riberas', '23/04/2026', 'N'),
('C-0079', 'Sofia Munoz Castillo', '642-827-020', 'Leganés', 'Maridaje con quesos', '12/01/2026', 'S'),
('C-0015', 'Ainhoa Sanz Guerrero', '+34 678 348 018', 'Alcobendas', 'Cata de Riberas', '21/06/2025', 'N'),
('C-0116', 'Rubén  Gómez Sánchez', '698645236', 'Alcobendas', 'Burbujas para Navidad', '30/10/2024', 'S'),
('C-0019', 'sergio navarro domínguez', '(690) 891 321', 'Tres Cantos', 'Maridaje con quesos', '28/11/2024', 'N'),
('C-0014', 'Ana Prieto Castro', '631-029-351', 'Madrid', 'Maridaje con quesos', '22/04/2024', 'N'),
('C-0024', 'Alba Lozano García', '(605) 342 754', 'Getafe', 'Cata de blancos atlánticos', '28/09/2024', 'N'),
('C-0047', 'Alvaro Gomez Medina', '+34 653 877 245', 'Leganés', 'Cata de blancos atlánticos', '13/02/2026', 'S'),
('C-0030', 'Martín  Rubio Méndez', '679-634-663', 'Pozuelo', 'Cata de blancos atlánticos', '06/11/2024', 'S'),
('C-0064', 'Óscar  Martínez Cano', '690 66 82 76', 'Madrid', 'Burbujas para Navidad', '29/07/2026', 'N'),
('C-0058', 'ÁLVARO CANO NAVARRO', '+34 674 692 068', 'Madrid', 'Cata de blancos atlánticos', '12/10/2024', 'N'),
('C-0158', 'Iván Ruiz Castro', '+34 612 626 733', 'Madrid', 'Burbujas para Navidad', '12/11/2024', 'S'),
('C-0076', 'Alba  Guerrero Gil', '0034617160503', 'Alcobendas', 'Burbujas para Navidad', '22/09/2025', 'N'),
('C-0029', 'MARTÍN RUBIO MÉNDEZ', '679634663', 'Pozuelo', 'Jerez para principiantes', '30/12/2024', 'S'),
('C-0081', 'Ainhoa Molina Ortiz', '0034670336011', 'Madrid', 'Burbujas para Navidad', '24/06/2024', 'S'),
('C-0129', 'Adrian Rubio Perez', '638-930-371', 'Madrid', 'Cata de Riberas', '22/11/2024', 'N'),
('C-0037', 'PABLO SÁNCHEZ SERRANO', '(619) 423 467', 'Leganés', 'Burbujas para Navidad', '29/04/2026', 'N'),
('C-0036', 'mario calvo calvo', '', 'Madrid', 'Burbujas para Navidad', '25/01/2026', 'S'),
('C-0063', 'Óscar Martínez Cano', '690-668-276', 'Madrid', 'Cata de blancos atlánticos', '23/02/2026', 'N'),
('C-0103', 'Jorge Martinez Castillo', '+34 639 933 485', 'Leganés', 'Cata de blancos atlánticos', '15/08/2024', 'S'),
('C-0018', 'raquel prieto domínguez', '669245525', 'Majadahonda', 'Cata de Riberas', '11/03/2025', 'S'),
('C-0088', 'Nuria Sanz Torres', '675-668-664', 'Madrid', 'Cata de Riberas', '14/08/2024', 'N'),
('C-0056', 'inés gómez ortiz', '616-523-186', 'Las Rozas', 'Cata de blancos atlánticos', '09/10/2024', 'N'),
('C-0185', 'Daniel  Calvo Álvarez', '681419800', 'Getafe', 'Maridaje con quesos', '17/05/2024', 'N'),
('C-0089', 'Raquel Guerrero Moreno', '694254194', 'Majadahonda', 'Burbujas para Navidad', '25/11/2025', 'S'),
('C-0155', 'JORGE SANTOS GARCÍA', '647 78 63 15', 'Las Rozas', 'Cata de Riberas', '02/06/2025', 'S'),
('C-0040', 'AINHOA GUERRERO CASTILLO', '(628) 358 634', 'Tres Cantos', 'Cata de Riberas', '17/04/2026', 'S'),
('C-0003', 'víctor lozano sánchez', '673 13 94 81', 'Getafe', 'Burbujas para Navidad', '28/08/2025', 'S'),
('C-0173', 'ELENA MEDINA VÁZQUEZ', '677416872', 'Madrid', 'Burbujas para Navidad', '20/08/2024', 'N'),
('C-0025', 'José García Méndez', '+34 677 267 455', 'Madrid', 'Burbujas para Navidad', '13/12/2024', 'S'),
('C-0117', 'ÍÑIGO RUIZ GARCÍA', '652 70 72 32', 'Pozuelo', 'Vinos naturales', '27/09/2025', 'S'),
('C-0126', 'Rocio Munoz Garrido', '0034686540689', 'Leganés', 'Vinos naturales', '11/09/2024', 'N'),
('C-0035', 'Mario Calvo Calvo', '(630) 237 701', 'Madrid', 'Cata de Riberas', '07/04/2026', 'S'),
('C-0033', 'Carmen Santos Gil', '0034670580066', 'Leganés', 'Jerez para principiantes', '27/08/2025', 'S'),
('C-0045', 'Diego Sánchez Iglesias', '613824132', 'Getafe', 'Cata de Riberas', '23/10/2024', 'S'),
('C-0039', 'JORGE ÁLVAREZ GARRIDO', '(644) 964 141', 'Leganés', 'Vinos naturales', '23/09/2026', 'S'),
('C-0157', 'Inés Vázquez Díaz', '694 03 27 84', 'Leganés', 'Maridaje con quesos', '17/02/2026', 'N'),
('C-0077', 'IRENE GUERRERO GIL', '686-603-535', 'Tres Cantos', 'Jerez para principiantes', '10/03/2025', 'S'),
('C-0154', 'Jorge  Santos García', '647786315', 'Las Rozas', 'Maridaje con quesos', '08/01/2025', 'S'),
('C-0130', 'Begona Castillo Perez', '+34 636 107 974', 'Pozuelo', 'Cata de blancos atlánticos', '19/11/2025', 'S'),
('C-0023', 'Alba  Lozano García', '0034605342754', 'Getafe', 'Jerez para principiantes', '20/09/2024', 'N'),
('C-0166', 'Marta Muñoz Romero', '0034695069296', 'Las Rozas', 'Maridaje con quesos', '07/09/2024', 'S'),
('C-0156', '0034647786315', '', 'Las Rozas', 'Vinos naturales', '20/09/2024', 'S'),
('C-0082', 'LUCÍA MARTÍNEZ SANZ', '659 31 86 58', 'Leganés', 'Maridaje con quesos', '18/09/2026', 'S'),
('C-0012', 'Jorge  Méndez Muñoz', '0034686840772', 'Leganés', 'Cata de blancos atlánticos', '06/07/2024', 'S'),
('C-0174', 'Víctor  Fernández Fernández', '613663554', 'Alcobendas', 'Maridaje con quesos', '30/09/2024', 'N'),
('C-0168', 'PABLO VÁZQUEZ NAVARRO', '625-513-978', 'Leganés', 'Cata de Riberas', '05/07/2024', 'N'),
('C-0177', 'LUCÍA LÓPEZ SANTOS', '(624) 316 178', 'Alcobendas', 'Maridaje con quesos', '19/08/2025', 'N'),
('C-0080', 'Martín Moreno Méndez', '667-506-912', 'Madrid', 'Cata de blancos atlánticos', '13/03/2024', 'S');
-- source_tasting_signups: 195 filas

-- Segmentos de partida (del menú de activación del brief). Se guarda la regla, no la lista.
truncate segment restart identity;
insert into segment (name, description, definition) values
('Segunda compra (onboarding)',
 'Compraron una vez hace entre 30 y 90 días y no han repetido. La segunda compra es donde empieza la relación.',
 '{"channel":"email","max_purchases":1,"min_days_since_first":30,"max_days_since_first":90}'),
('Reactivación: inactivos con permiso',
 'Más de 9 meses sin comprar y con permiso de email. Secuencia de 2 envíos con parada y supresión de quien no abra.',
 '{"channel":"email","lifecycle":["lapsed"]}'),
('Asistentes a catas que nunca compraron',
 'Prospects con permiso de WhatsApp. La única audiencia donde un descuento está justificado.',
 '{"channel":"whatsapp","lifecycle":["prospect"]}'),
('Top 10 %: acceso anticipado',
 'El 10 % que más gasta. Sin descuento: acceso anticipado a las catas y a los vinos de añada limitada.',
 '{"channel":"email","top_value_decile":true}');


-- ============================ RESOLUCIÓN ============================
select * from run_resolution();
