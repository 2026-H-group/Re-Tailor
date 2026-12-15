-- Re:Tailor PostgreSQL / Supabase schema proposal
-- Review-only draft. Do not apply until the owner confirms the open decisions.
-- Includes the tested function, policy, and grant updates applied to production.
-- This is a full schema proposal, not a migration to rerun against an existing DB.
-- Money is stored in integer JPY. Images are stored in Supabase Storage; only
-- object paths are stored in these tables.

create type public.listing_status as enum (
  'draft',
  'active',
  'reserved',
  'sold',
  'withdrawn'
);

create type public.order_status as enum (
  'pending_payment',
  'paid',
  'completed',
  'cancelled',
  'payment_failed'
);

create type public.order_item_status as enum (
  'awaiting_shipment',
  'shipped',
  'completed',
  'cancelled'
);

create type public.notification_type as enum (
  'purchase_confirmed',
  'shipment_sent',
  'receipt_confirmed',
  'system'
);

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null,
  display_name text not null,
  bio text,
  avatar_path text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index profiles_username_lower_uidx
  on public.profiles (lower(username));

-- Create a public profile row for every Supabase Auth account. Detailed
-- member fields can be completed during the application's onboarding flow.
create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_suffix text := substr(replace(new.id::text, '-', ''), 1, 8);
  v_base text;
begin
  v_base := coalesce(
    nullif(trim(new.raw_user_meta_data ->> 'username'), ''),
    nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
    'member'
  );

  insert into public.profiles (id, username, display_name)
  values (
    new.id,
    left(v_base, 40) || '_' || v_suffix,
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''),
      nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
      'Member'
    )
  );

  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_auth_user();

create table public.member_details (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  last_name text not null,
  first_name text not null,
  last_name_kana text not null,
  first_name_kana text not null,
  gender text check (gender in ('male', 'female', 'other', 'unspecified')),
  birth_date date,
  phone text not null,
  updated_at timestamptz not null default now()
);

create type public.identity_verification_status as enum (
  'not_submitted',
  'pending',
  'verified',
  'rejected'
);

create table public.identity_verifications (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  status public.identity_verification_status not null default 'not_submitted',
  submitted_at timestamptz,
  verified_at timestamptz,
  reviewer_note text,
  updated_at timestamptz not null default now()
);

create table public.shipping_addresses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  recipient_name text not null,
  postal_code text not null,
  address text not null,
  phone text not null,
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index shipping_addresses_one_default_uidx
  on public.shipping_addresses (user_id)
  where is_default;

create table public.categories (
  id uuid primary key default gen_random_uuid(),
  parent_id uuid references public.categories(id) on delete set null,
  name text not null unique,
  description text,
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.styles (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  name text not null unique,
  description text,
  sort_order integer not null default 0,
  is_active boolean not null default true
);

create table public.genres (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  name text not null unique,
  sort_order integer not null default 0,
  is_active boolean not null default true
);

create table public.sizes (
  id uuid primary key default gen_random_uuid(),
  group_name text not null,
  code text not null,
  name text not null,
  sort_order integer not null default 0,
  is_active boolean not null default true,
  unique (group_name, code)
);

create table public.colors (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  name text not null,
  sort_order integer not null default 0,
  is_active boolean not null default true
);

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  receipt_no text not null unique
    default (
      'RT-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12))
    ),
  buyer_id uuid not null references public.profiles(id) on delete restrict,
  status public.order_status not null default 'pending_payment',
  subtotal_yen bigint not null check (subtotal_yen >= 0),
  shipping_fee_yen bigint not null default 0 check (shipping_fee_yen >= 0),
  total_yen bigint not null check (total_yen = subtotal_yen + shipping_fee_yen),
  currency char(3) not null default 'JPY' check (currency = 'JPY'),
  payment_provider text,
  payment_reference text unique,
  reserved_until timestamptz not null,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  completed_at timestamptz
);

create index orders_buyer_created_idx
  on public.orders (buyer_id, created_at desc);

create table public.order_shipping_details (
  order_id uuid primary key references public.orders(id) on delete cascade,
  buyer_id uuid not null references public.profiles(id) on delete restrict,
  recipient_name text not null,
  postal_code text not null,
  address text not null,
  phone text not null,
  created_at timestamptz not null default now()
);

create table public.listings (
  id uuid primary key default gen_random_uuid(),
  seller_id uuid not null references public.profiles(id) on delete restrict,
  category_id uuid references public.categories(id) on delete set null,
  style_id uuid references public.styles(id) on delete set null,
  size_id uuid references public.sizes(id) on delete set null,
  color_id uuid references public.colors(id) on delete set null,
  title text not null,
  item_type text,
  condition_label text,
  brand text,
  material text,
  original_purchase_date date,
  description text,
  price_yen bigint not null check (price_yen > 0),
  buyer_shipping_fee_yen bigint not null default 0
    check (buyer_shipping_fee_yen >= 0),
  shipping_method text not null,
  shipping_handling text not null,
  shipping_cost_policy text not null,
  return_policy text not null,
  status public.listing_status not null default 'draft',
  reservation_order_id uuid references public.orders(id) on delete set null,
  reserved_until timestamptz,
  published_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, seller_id),
  check ((status = 'reserved') = (reservation_order_id is not null)),
  check ((status = 'reserved') = (reserved_until is not null))
);

create index listings_active_created_idx
  on public.listings (created_at desc)
  where status = 'active';

create index listings_seller_status_idx
  on public.listings (seller_id, status, created_at desc);

create table public.listing_genres (
  listing_id uuid not null references public.listings(id) on delete cascade,
  genre_id uuid not null references public.genres(id) on delete restrict,
  primary key (listing_id, genre_id)
);

create table public.listing_images (
  id uuid primary key default gen_random_uuid(),
  listing_id uuid not null references public.listings(id) on delete cascade,
  storage_path text not null unique,
  alt_text text,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

create table public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete restrict,
  listing_id uuid not null,
  seller_id uuid not null references public.profiles(id) on delete restrict,
  product_name text not null,
  category_name text,
  item_type text,
  style_name text,
  condition_label text,
  brand text,
  size_label text,
  color_label text,
  material text,
  unit_price_yen bigint not null check (unit_price_yen > 0),
  shipping_method text not null,
  tracking_number text,
  status public.order_item_status not null default 'awaiting_shipment',
  created_at timestamptz not null default now(),
  shipped_at timestamptz,
  received_at timestamptz,
  unique (id, seller_id),
  foreign key (listing_id, seller_id)
    references public.listings(id, seller_id) on delete restrict
);

create unique index order_items_one_active_sale_per_listing_uidx
  on public.order_items (listing_id)
  where status <> 'cancelled';

create index order_items_order_idx
  on public.order_items (order_id);

create index order_items_seller_status_idx
  on public.order_items (seller_id, status, created_at desc);

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  type public.notification_type not null,
  title text not null,
  body text not null,
  order_id uuid references public.orders(id) on delete cascade,
  order_item_id uuid references public.order_items(id) on delete cascade,
  read_at timestamptz,
  created_at timestamptz not null default now()
);

create unique index notifications_transaction_event_uidx
  on public.notifications (user_id, type, order_item_id)
  where order_item_id is not null;

create index notifications_user_created_idx
  on public.notifications (user_id, created_at desc);

create index notifications_user_unread_idx
  on public.notifications (user_id, created_at desc)
  where read_at is null;

create table public.favorites (
  user_id uuid not null references public.profiles(id) on delete cascade,
  listing_id uuid not null references public.listings(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, listing_id)
);

create table public.follows (
  follower_id uuid not null references public.profiles(id) on delete cascade,
  followed_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower_id, followed_id),
  check (follower_id <> followed_id)
);

create table public.carts (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.cart_items (
  user_id uuid not null references public.carts(user_id) on delete cascade,
  listing_id uuid not null references public.listings(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, listing_id)
);

create table public.browsing_history (
  user_id uuid not null references public.profiles(id) on delete cascade,
  listing_id uuid not null references public.listings(id) on delete cascade,
  last_viewed_at timestamptz not null default now(),
  primary key (user_id, listing_id)
);

create table public.closet_items (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  source_order_item_id uuid references public.order_items(id) on delete set null,
  name text not null,
  category_name text,
  size_label text,
  color_label text,
  image_path text,
  garment_length text,
  body_width text,
  sleeve_length text,
  season text,
  style_name text,
  created_at timestamptz not null default now()
);

create unique index closet_items_one_copy_per_purchase_uidx
  on public.closet_items (user_id, source_order_item_id)
  where source_order_item_id is not null;

create table public.reviews (
  id uuid primary key default gen_random_uuid(),
  order_item_id uuid not null,
  author_id uuid not null references public.profiles(id) on delete restrict,
  target_user_id uuid not null references public.profiles(id) on delete restrict,
  rating smallint not null check (rating between 1 and 5),
  comment text,
  created_at timestamptz not null default now(),
  unique (order_item_id, author_id),
  foreign key (order_item_id, target_user_id)
    references public.order_items(id, seller_id) on delete restrict
);

create index reviews_target_created_idx
  on public.reviews (target_user_id, created_at desc);

create table public.payment_methods (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  provider text not null,
  provider_payment_method_id text not null,
  card_brand text,
  last4 char(4),
  exp_month smallint check (exp_month between 1 and 12),
  exp_year smallint,
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  unique (provider, provider_payment_method_id)
);

create unique index payment_methods_one_default_uidx
  on public.payment_methods (user_id)
  where is_default;

create table public.admin_users (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table public.announcements (
  id uuid primary key default gen_random_uuid(),
  administrator_id uuid references public.admin_users(user_id) on delete set null,
  notice_type text not null,
  title text not null,
  content text not null,
  image_path text,
  link_url text,
  is_visible boolean not null default false,
  starts_at timestamptz,
  ends_at timestamptz,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ends_at is null or starts_at is null or ends_at > starts_at)
);

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

create trigger profiles_set_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();
create trigger member_details_set_updated_at
  before update on public.member_details
  for each row execute function public.set_updated_at();
create trigger identity_verifications_set_updated_at
  before update on public.identity_verifications
  for each row execute function public.set_updated_at();
create trigger shipping_addresses_set_updated_at
  before update on public.shipping_addresses
  for each row execute function public.set_updated_at();
create trigger categories_set_updated_at
  before update on public.categories
  for each row execute function public.set_updated_at();
create trigger listings_set_updated_at
  before update on public.listings
  for each row execute function public.set_updated_at();
create trigger carts_set_updated_at
  before update on public.carts
  for each row execute function public.set_updated_at();
create trigger announcements_set_updated_at
  before update on public.announcements
  for each row execute function public.set_updated_at();

-- Reserve one or more active listings before asking the payment provider to
-- collect payment. The caller must handle payment and then confirm it using a
-- verified provider webhook; never trust a client-supplied "paid" flag.
create or replace function public.reserve_order(
  p_listing_ids uuid[],
  p_shipping_address_id uuid
)
returns table (
  order_id uuid,
  subtotal_yen bigint,
  shipping_fee_yen bigint,
  total_yen bigint,
  reserved_until timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_buyer_id uuid := auth.uid();
  v_count integer;
  v_active_count integer;
  v_subtotal bigint;
  v_shipping_fee bigint;
  v_order_id uuid;
  v_reserved_until timestamptz := now() + interval '15 minutes';
  v_recipient_name text;
  v_postal_code text;
  v_address text;
  v_phone text;
begin
  if v_buyer_id is null then
    raise exception '認証が必要です';
  end if;

  if coalesce(cardinality(p_listing_ids), 0) = 0 then
    raise exception '購入する商品を指定してください';
  end if;

  perform 1
  from public.listings l
  where l.id = any(p_listing_ids)
  order by l.id
  for update;

  select count(distinct l.id),
         count(*) filter (
           where l.status = 'active' and l.seller_id <> v_buyer_id
         ),
         coalesce(sum(l.price_yen), 0),
         coalesce(sum(l.buyer_shipping_fee_yen), 0)
    into v_count, v_active_count, v_subtotal, v_shipping_fee
  from public.listings l
  where l.id = any(p_listing_ids);

  if v_count <> cardinality(p_listing_ids)
     or v_active_count <> cardinality(p_listing_ids) then
    raise exception '購入可能な商品が含まれていないか、自分の商品が選択されています';
  end if;

  select a.recipient_name, a.postal_code, a.address, a.phone
    into v_recipient_name, v_postal_code, v_address, v_phone
  from public.shipping_addresses a
  where a.id = p_shipping_address_id
    and a.user_id = v_buyer_id;

  if not found then
    raise exception '配送先が見つかりません';
  end if;

  insert into public.orders (
    buyer_id,
    status,
    subtotal_yen,
    shipping_fee_yen,
    total_yen,
    reserved_until
  )
  values (
    v_buyer_id,
    'pending_payment',
    v_subtotal,
    v_shipping_fee,
    v_subtotal + v_shipping_fee,
    v_reserved_until
  )
  returning id into v_order_id;

  insert into public.order_shipping_details (
    order_id, buyer_id, recipient_name, postal_code, address, phone
  )
  values (
    v_order_id, v_buyer_id, v_recipient_name, v_postal_code, v_address, v_phone
  );

  update public.listings l
  set status = 'reserved',
      reservation_order_id = v_order_id,
      reserved_until = v_reserved_until,
      updated_at = now()
  where l.id = any(p_listing_ids)
    and l.status = 'active'
    and l.seller_id <> v_buyer_id;

  get diagnostics v_active_count = row_count;
  if v_active_count <> cardinality(p_listing_ids) then
    raise exception '商品の確保に失敗しました。再度お試しください';
  end if;

  insert into public.order_items (
    order_id,
    listing_id,
    seller_id,
    product_name,
    category_name,
    item_type,
    style_name,
    condition_label,
    brand,
    size_label,
    color_label,
    material,
    unit_price_yen,
    shipping_method
  )
  select
    v_order_id,
    l.id,
    l.seller_id,
    l.title,
    c.name,
    l.item_type,
    s.name,
    l.condition_label,
    l.brand,
    z.name,
    co.name,
    l.material,
    l.price_yen,
    l.shipping_method
  from public.listings l
  left join public.categories c on c.id = l.category_id
  left join public.styles s on s.id = l.style_id
  left join public.sizes z on z.id = l.size_id
  left join public.colors co on co.id = l.color_id
  where l.id = any(p_listing_ids);

  return query
  select v_order_id, v_subtotal, v_shipping_fee,
         v_subtotal + v_shipping_fee, v_reserved_until;
end;
$$;

-- Call only from trusted server code after verifying the payment-provider
-- webhook signature and the payment amount/currency.
create or replace function public.confirm_order_payment(
  p_order_id uuid,
  p_provider text,
  p_payment_reference text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status public.order_status;
  v_reference text;
  v_reserved_until timestamptz;
  v_item_count integer;
  v_listing_count integer;
begin
  if nullif(trim(p_provider), '') is null
     or nullif(trim(p_payment_reference), '') is null then
    raise exception '決済事業者と決済参照IDが必要です';
  end if;

  select o.status, o.payment_reference, o.reserved_until
    into v_status, v_reference, v_reserved_until
  from public.orders o
  where o.id = p_order_id
  for update;

  if not found then
    raise exception '注文が見つかりません';
  end if;

  if v_status = 'paid' and v_reference = p_payment_reference then
    return;
  end if;

  if v_status <> 'pending_payment' then
    raise exception '支払いを確定できない注文状態です';
  end if;

  if v_reserved_until <= now() then
    raise exception '商品の予約期限が切れています';
  end if;

  update public.orders
  set status = 'paid',
      payment_provider = p_provider,
      payment_reference = p_payment_reference,
      paid_at = now()
  where id = p_order_id;

  update public.listings
  set status = 'sold',
      reservation_order_id = null,
      reserved_until = null,
      updated_at = now()
  where reservation_order_id = p_order_id
    and status = 'reserved';

  get diagnostics v_listing_count = row_count;

  select count(*) into v_item_count
  from public.order_items oi
  where oi.order_id = p_order_id;

  if v_item_count = 0 or v_listing_count <> v_item_count then
    raise exception '予約状態と注文商品が一致しません';
  end if;

  insert into public.notifications (
    user_id, type, title, body, order_id, order_item_id
  )
  select
    oi.seller_id,
    'purchase_confirmed',
    '商品が購入されました',
    oi.product_name || 'の購入が確定しました。',
    oi.order_id,
    oi.id
  from public.order_items oi
  where oi.order_id = p_order_id
  on conflict (user_id, type, order_item_id)
    where order_item_id is not null
    do nothing;
end;
$$;

-- Call from trusted server code on verified payment failure/cancellation, or
-- from a scheduled job when a pending reservation expires.
create or replace function public.release_order_reservation(
  p_order_id uuid,
  p_failed boolean default false
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status public.order_status;
  v_reserved_until timestamptz;
begin
  if p_failed is null then
    raise exception 'p_failed に NULL は指定できません';
  end if;

  select o.status, o.reserved_until
    into v_status, v_reserved_until
  from public.orders o
  where o.id = p_order_id
  for update;

  if not found then
    raise exception '注文が見つかりません';
  end if;

  if v_status <> 'pending_payment' then
    return;
  end if;

  if not p_failed and v_reserved_until > pg_catalog.now() then
    raise exception '商品の予約期限がまだ切れていません';
  end if;

  update public.orders
  set status = case
        when p_failed then 'payment_failed'::public.order_status
        else 'cancelled'::public.order_status
      end
  where id = p_order_id;

  update public.listings
  set status = 'active',
      reservation_order_id = null,
      reserved_until = null,
      updated_at = pg_catalog.now()
  where reservation_order_id = p_order_id
    and status = 'reserved';

  update public.order_items
  set status = 'cancelled'
  where order_id = p_order_id
    and status = 'awaiting_shipment';
end;
$$;

create or replace function public.mark_order_item_shipped(
  p_order_item_id uuid,
  p_tracking_number text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_seller_id uuid;
  v_buyer_id uuid;
  v_order_id uuid;
  v_product_name text;
  v_item_status public.order_item_status;
  v_order_status public.order_status;
begin
  select oi.seller_id, o.buyer_id, oi.order_id, oi.product_name, oi.status, o.status
    into v_seller_id, v_buyer_id, v_order_id, v_product_name, v_item_status, v_order_status
  from public.order_items oi
  join public.orders o on o.id = oi.order_id
  where oi.id = p_order_item_id
  for update of oi;

  if not found then
    raise exception '取引商品が見つかりません';
  end if;

  if auth.uid() is distinct from v_seller_id then
    raise exception 'この取引を発送済みにする権限がありません';
  end if;

  if v_order_status <> 'paid' then
    raise exception '支払い済みの注文だけ発送済みにできます';
  end if;

  if v_item_status <> 'awaiting_shipment' then
    raise exception '発送待ちの商品だけ発送済みにできます';
  end if;

  update public.order_items
  set status = 'shipped',
      shipped_at = now(),
      tracking_number = nullif(trim(p_tracking_number), '')
  where id = p_order_item_id;

  insert into public.notifications (
    user_id, type, title, body, order_id, order_item_id
  )
  values (
    v_buyer_id,
    'shipment_sent',
    '商品が発送されました',
    v_product_name || 'が発送されました。',
    v_order_id,
    p_order_item_id
  )
  on conflict (user_id, type, order_item_id)
    where order_item_id is not null
    do nothing;
end;
$$;

create or replace function public.confirm_item_received(p_order_item_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_id uuid;
  v_buyer_id uuid;
  v_order_status public.order_status;
  v_seller_id uuid;
  v_product_name text;
  v_item_status public.order_item_status;
begin
  select oi.order_id
    into v_order_id
  from public.order_items oi
  where oi.id = p_order_item_id;

  if not found then
    raise exception '取引商品が見つかりません';
  end if;

  select o.buyer_id, o.status
    into v_buyer_id, v_order_status
  from public.orders o
  where o.id = v_order_id
  for update;

  if not found then
    raise exception '注文が見つかりません';
  end if;

  select oi.seller_id, oi.product_name, oi.status
    into v_seller_id, v_product_name, v_item_status
  from public.order_items oi
  where oi.id = p_order_item_id
    and oi.order_id = v_order_id
  for update;

  if not found then
    raise exception '注文商品が見つかりません';
  end if;

  if auth.uid() is distinct from v_buyer_id then
    raise exception 'この取引を完了する権限がありません';
  end if;

  if v_item_status <> 'completed' then
    if v_order_status <> 'paid' then
      raise exception '支払い済みの注文だけ受取完了にできます';
    end if;

    if v_item_status <> 'shipped' then
      raise exception '発送済みの商品だけ受取完了にできます';
    end if;

    update public.order_items
    set status = 'completed',
        received_at = pg_catalog.now()
    where id = p_order_item_id
      and order_id = v_order_id;

    insert into public.notifications (
      user_id, type, title, body, order_id, order_item_id
    )
    values (
      v_seller_id,
      'receipt_confirmed',
      '受取完了のお知らせ',
      v_product_name || 'の受取が完了しました。',
      v_order_id,
      p_order_item_id
    )
    on conflict (user_id, type, order_item_id)
      where order_item_id is not null
      do nothing;
  end if;

  update public.orders o
  set status = 'completed',
      completed_at = coalesce(o.completed_at, pg_catalog.now())
  where o.id = v_order_id
    and o.status = 'paid'
    and not exists (
      select 1
      from public.order_items oi
      where oi.order_id = v_order_id
        and oi.status <> 'completed'
    );
end;
$$;

create or replace function public.mark_notification_read(p_notification_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception '認証が必要です';
  end if;

  update public.notifications
  set read_at = coalesce(read_at, now())
  where id = p_notification_id
    and user_id = auth.uid();

  if not found then
    raise exception '通知が見つからないか、更新する権限がありません';
  end if;
end;
$$;

create or replace function public.is_current_user_paid_order_seller(p_order_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.orders o
    join public.order_items oi on oi.order_id = o.id
    where o.id = p_order_id
      and o.status in ('paid', 'completed')
      and oi.seller_id = auth.uid()
  );
$$;

-- Turn on RLS before exposing these tables through the Supabase API.
alter table public.profiles enable row level security;
alter table public.member_details enable row level security;
alter table public.identity_verifications enable row level security;
alter table public.shipping_addresses enable row level security;
alter table public.categories enable row level security;
alter table public.styles enable row level security;
alter table public.genres enable row level security;
alter table public.sizes enable row level security;
alter table public.colors enable row level security;
alter table public.orders enable row level security;
alter table public.order_shipping_details enable row level security;
alter table public.listings enable row level security;
alter table public.listing_genres enable row level security;
alter table public.listing_images enable row level security;
alter table public.order_items enable row level security;
alter table public.notifications enable row level security;
alter table public.favorites enable row level security;
alter table public.follows enable row level security;
alter table public.carts enable row level security;
alter table public.cart_items enable row level security;
alter table public.browsing_history enable row level security;
alter table public.closet_items enable row level security;
alter table public.reviews enable row level security;
alter table public.payment_methods enable row level security;
alter table public.admin_users enable row level security;
alter table public.announcements enable row level security;

create policy "profiles are publicly readable"
  on public.profiles for select using (true);
create policy "users insert own profile"
  on public.profiles for insert to authenticated
  with check (id = auth.uid());
create policy "users update own profile"
  on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create policy "users read own member details"
  on public.member_details for select to authenticated
  using (user_id = auth.uid());
create policy "users insert own member details"
  on public.member_details for insert to authenticated
  with check (user_id = auth.uid());
create policy "users update own member details"
  on public.member_details for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy "users read own identity verification"
  on public.identity_verifications for select to authenticated
  using (user_id = auth.uid());

create policy "users manage own shipping addresses"
  on public.shipping_addresses for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy "active categories are readable"
  on public.categories for select using (is_active);
create policy "active styles are readable"
  on public.styles for select using (is_active);
create policy "active genres are readable"
  on public.genres for select using (is_active);
create policy "active sizes are readable"
  on public.sizes for select using (is_active);
create policy "active colors are readable"
  on public.colors for select using (is_active);

create policy "published listings and seller own listings are readable"
  on public.listings for select
  using (
    status in ('active', 'sold')
    or seller_id = auth.uid()
    or exists (
      select 1
      from public.orders o
      where o.id = reservation_order_id
        and o.buyer_id = auth.uid()
    )
  );
create policy "users create own listings"
  on public.listings for insert to authenticated
  with check (seller_id = auth.uid() and status in ('draft', 'active'));
create policy "users update own unsold listings"
  on public.listings for update to authenticated
  using (
    seller_id = auth.uid()
    and status in ('draft', 'active', 'withdrawn')
  )
  with check (
    seller_id = auth.uid()
    and status in ('draft', 'active', 'withdrawn')
  );

create policy "listing genres follow listing visibility"
  on public.listing_genres for select
  using (
    exists (
      select 1 from public.listings l
      where l.id = listing_id
        and (l.status in ('active', 'sold') or l.seller_id = auth.uid())
    )
  );
create policy "sellers manage genres on own editable listings"
  on public.listing_genres for all to authenticated
  using (
    exists (
      select 1 from public.listings l
      where l.id = listing_id
        and l.seller_id = auth.uid()
        and l.status in ('draft', 'active', 'withdrawn')
    )
  )
  with check (
    exists (
      select 1 from public.listings l
      where l.id = listing_id
        and l.seller_id = auth.uid()
        and l.status in ('draft', 'active', 'withdrawn')
    )
  );

create policy "listing images follow listing visibility"
  on public.listing_images for select
  using (
    exists (
      select 1 from public.listings l
      where l.id = listing_id
        and (
          l.status in ('active', 'sold')
          or l.seller_id = auth.uid()
          or exists (
            select 1
            from public.orders o
            where o.id = l.reservation_order_id
              and o.buyer_id = auth.uid()
          )
        )
    )
  );
create policy "sellers manage images on own editable listings"
  on public.listing_images for all to authenticated
  using (
    exists (
      select 1 from public.listings l
      where l.id = listing_id
        and l.seller_id = auth.uid()
        and l.status in ('draft', 'active', 'withdrawn')
    )
  )
  with check (
    exists (
      select 1 from public.listings l
      where l.id = listing_id
        and l.seller_id = auth.uid()
        and l.status in ('draft', 'active', 'withdrawn')
    )
  );

create policy "buyers read own orders"
  on public.orders for select to authenticated
  using (buyer_id = auth.uid());
create policy "buyer and transaction sellers read shipping details"
  on public.order_shipping_details for select to authenticated
  using (
    buyer_id = auth.uid()
    or public.is_current_user_paid_order_seller(order_id)
  );
create policy "buyer and seller read own transaction items"
  on public.order_items for select to authenticated
  using (
    (seller_id = auth.uid()
      and public.is_current_user_paid_order_seller(order_id))
    or exists (
      select 1 from public.orders o
      where o.id = order_id and o.buyer_id = auth.uid()
    )
  );

create policy "users read own notifications"
  on public.notifications for select to authenticated
  using (user_id = auth.uid());

create policy "users manage own favorites"
  on public.favorites for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "users manage own follows"
  on public.follows for all to authenticated
  using (follower_id = auth.uid()) with check (follower_id = auth.uid());
create policy "users manage own cart"
  on public.carts for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "users manage own cart items"
  on public.cart_items for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "users manage own browsing history"
  on public.browsing_history for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "users manage own closet"
  on public.closet_items for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy "reviews are publicly readable"
  on public.reviews for select using (true);
create policy "buyers review completed purchases"
  on public.reviews for insert to authenticated
  with check (
    author_id = auth.uid()
    and exists (
      select 1
      from public.order_items oi
      join public.orders o on o.id = oi.order_id
      where oi.id = order_item_id
        and o.buyer_id = auth.uid()
        and o.status = 'completed'
        and oi.status = 'completed'
        and oi.seller_id = target_user_id
    )
  );

create policy "users read own payment methods"
  on public.payment_methods for select to authenticated
  using (user_id = auth.uid());

create policy "admins read admin roster"
  on public.admin_users for select to authenticated
  using (user_id = auth.uid());
create policy "visible announcements are public"
  on public.announcements for select
  using (
    is_visible
    and (starts_at is null or starts_at <= now())
    and (ends_at is null or ends_at > now())
  );
create policy "admins manage announcements"
  on public.announcements for all to authenticated
  using (
    exists (
      select 1 from public.admin_users a
      where a.user_id = auth.uid()
    )
  )
  with check (
    exists (
      select 1 from public.admin_users a
      where a.user_id = auth.uid()
    )
  );

-- Supabase access is permission = GRANT plus row-level policy. These grants
-- provide only the operations for which policies/RPCs have been defined.
grant select on
  public.profiles,
  public.categories,
  public.styles,
  public.genres,
  public.sizes,
  public.colors,
  public.listings,
  public.listing_genres,
  public.listing_images,
  public.reviews,
  public.announcements
to anon, authenticated;

grant select, insert, update, delete on
  public.profiles,
  public.member_details,
  public.shipping_addresses,
  public.favorites,
  public.follows,
  public.carts,
  public.cart_items,
  public.browsing_history,
  public.closet_items
to authenticated;

grant insert, update on
  public.listings,
  public.listing_genres,
  public.listing_images,
  public.announcements
to authenticated;

grant insert on public.reviews to authenticated;
grant delete on
  public.listing_genres,
  public.listing_images,
  public.announcements
to authenticated;

grant select on
  public.identity_verifications,
  public.orders,
  public.order_shipping_details,
  public.order_items,
  public.notifications,
  public.payment_methods,
  public.admin_users
to authenticated;

grant usage on schema public to service_role;
grant all privileges on all tables in schema public to service_role;

-- RPC permissions. Payment confirmation and reservation release are trusted
-- server/webhook operations, not functions for browsers to call.
revoke all on function public.handle_new_auth_user() from public, anon, authenticated;
revoke all on function public.set_updated_at() from public, anon, authenticated;
revoke all on function public.reserve_order(uuid[], uuid) from public, anon;
revoke all on function public.mark_order_item_shipped(uuid, text) from public, anon;
revoke all on function public.confirm_item_received(uuid) from public, anon;
revoke all on function public.mark_notification_read(uuid) from public, anon;
revoke all on function public.is_current_user_paid_order_seller(uuid)
  from public, anon;
revoke all on function public.confirm_order_payment(uuid, text, text)
  from public, anon, authenticated;
revoke all on function public.release_order_reservation(uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.reserve_order(uuid[], uuid) to authenticated;
grant execute on function public.mark_order_item_shipped(uuid, text) to authenticated;
grant execute on function public.confirm_item_received(uuid) to authenticated;
grant execute on function public.mark_notification_read(uuid) to authenticated;
grant execute on function public.is_current_user_paid_order_seller(uuid) to authenticated;
grant execute on function public.confirm_order_payment(uuid, text, text) to service_role;
grant execute on function public.release_order_reservation(uuid, boolean) to service_role;
