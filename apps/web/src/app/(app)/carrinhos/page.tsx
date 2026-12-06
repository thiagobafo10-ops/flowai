import { Suspense } from "react";
import Link from "next/link";
import { redirect } from "next/navigation";
import { CartFiltersBar } from "@/components/carts/cart-filters";
import { CartTable } from "@/components/carts/cart-table";
import { PixTable } from "@/components/carts/pix-table";
import { RequireOrg } from "@/components/require-org";
import { buttonVariants } from "@/components/ui/button";
import { listCarts, listPixOrders, PIX_PAGE_SIZE } from "@/lib/carts/queries";
import { cartsHref, parseCartFilters, type SearchParams } from "@/lib/carts/schemas";
import { getOrgTimezone } from "@/lib/crm/queries";
import { getActiveOrg } from "@/lib/org/active-org";
import { cn } from "@/lib/utils";

type Props = { searchParams: Promise<SearchParams> };

function CartsSkeleton() {
  return (
    <div aria-busy="true" aria-label="Carregando carrinhos" className="space-y-3 pt-4">
      <div className="h-8 animate-pulse rounded-lg bg-muted" />
      {Array.from({ length: 6 }).map((_, i) => <div key={i} className="h-10 animate-pulse rounded-lg bg-muted/60" />)}
    </div>
  );
}

const disabled = cn(buttonVariants({ variant: "outline" }), "pointer-events-none opacity-50");

const tabClass = (active: boolean) => cn("border-b-2 px-3 py-2 text-sm font-medium",
  active ? "border-foreground text-foreground" : "border-transparent text-muted-foreground hover:text-foreground");

function Tabs({ pix, pixTotal }: { pix: boolean; pixTotal: number }) {
  return (
    <nav aria-label="Abas" className="flex gap-2 border-b">
      <Link href="/carrinhos" aria-current={pix ? undefined : "page"} className={tabClass(!pix)}>Carrinhos</Link>
      <Link href="/carrinhos?aba=pix" aria-current={pix ? "page" : undefined} className={tabClass(pix)}>
        Pix não pago{pixTotal > 0 ? ` (${pixTotal})` : ""}
      </Link>
    </nav>
  );
}

const one = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);

async function CartsContent({ searchParams }: Props) {
  const sp = await searchParams;
  const org = await getActiveOrg();
  if (!org) return null;
  const pix = one(sp.aba) === "pix";
  const page = Math.max(1, Number.parseInt(one(sp.pagina) ?? "", 10) || 1);
  const pixList = await listPixOrders(org.id, pix ? page : 1);
  return (
    <div className="space-y-4">
      <Tabs pix={pix} pixTotal={pixList.total} />
      {pix ? <PixContent orgId={org.id} canAct={org.role !== "viewer"} page={page} list={pixList} />
        : <CartList searchParams={sp} orgId={org.id} canAct={org.role !== "viewer"} />}
    </div>
  );
}

async function PixContent({ orgId, canAct, page, list: { rows, total } }:
  { orgId: string; canAct: boolean; page: number; list: Awaited<ReturnType<typeof listPixOrders>> }) {
  if (page > 1 && rows.length === 0) redirect("/carrinhos?aba=pix");
  const timeZone = await getOrgTimezone(orgId);
  const totalPages = Math.max(1, Math.ceil(total / PIX_PAGE_SIZE));
  const href = (p: number) => `/carrinhos?aba=pix&pagina=${p}`;
  if (rows.length === 0) {
    return (
      <div className="flex flex-col items-center gap-3 rounded-xl border border-dashed p-10 text-center">
        <p className="font-medium">Nenhum Pix não pago nos últimos 30 dias.</p>
      </div>
    );
  }
  return (
    <>
      <p className="text-muted-foreground">Pix gerados e não pagos nos últimos 30 dias. A loja cancela o Pix cerca de 30 minutos depois.</p>
      <PixTable rows={rows} timeZone={timeZone} canAct={canAct} />
      <nav aria-label="Paginação" className="flex items-center justify-between gap-2">
        {page > 1 ? <Link href={href(page - 1)} className={buttonVariants({ variant: "outline" })}>Anterior</Link>
          : <span aria-disabled="true" className={disabled}>Anterior</span>}
        <span className="text-sm text-muted-foreground">Página {page} de {totalPages}</span>
        {page < totalPages ? <Link href={href(page + 1)} className={buttonVariants({ variant: "outline" })}>Próxima</Link>
          : <span aria-disabled="true" className={disabled}>Próxima</span>}
      </nav>
    </>
  );
}

async function CartList({ searchParams, orgId, canAct }: { searchParams: SearchParams; orgId: string; canAct: boolean }) {
  const filters = parseCartFilters(searchParams);

  const hasFilters = !!(filters.q || filters.period !== "all" || filters.commercialStatus || filters.recoveryStage || filters.eligible !== null);
  if (filters.error) {
    return (
      <div className="space-y-4">
        <CartFiltersBar filters={filters} />
        <p role="alert" className="text-sm text-destructive">{filters.error}</p>
      </div>
    );
  }
  const [{ rows, total }, timeZone] = await Promise.all([listCarts(orgId, filters), getOrgTimezone(orgId)]);
  if (filters.page > 1 && rows.length === 0) redirect(cartsHref(filters, { page: 1 }));
  const totalPages = Math.max(1, Math.ceil(total / filters.pageSize));

  return (
    <div className="space-y-4">
      <p className="text-muted-foreground">{total === 1 ? "1 carrinho" : `${total} carrinhos`}</p>
      {(total > 0 || hasFilters) && <CartFiltersBar filters={filters} />}
      {rows.length === 0 ? (
        <div className="flex flex-col items-center gap-3 rounded-xl border border-dashed p-10 text-center">
          {hasFilters ? (
            <>
              <p className="font-medium">Nenhum carrinho encontrado</p>
              <Link href="/carrinhos" className={buttonVariants({ variant: "outline" })}>Limpar filtros</Link>
            </>
          ) : (
            <p className="font-medium">Nenhum carrinho ainda. Os carrinhos abandonados da loja aparecem aqui.</p>
          )}
        </div>
      ) : (
        <>
          <CartTable rows={rows} timeZone={timeZone} canAct={canAct} />
          <nav aria-label="Paginação" className="flex items-center justify-between gap-2">
            {filters.page > 1 ? (
              <Link href={cartsHref(filters, { page: filters.page - 1 })} className={buttonVariants({ variant: "outline" })}>Anterior</Link>
            ) : <span aria-disabled="true" className={disabled}>Anterior</span>}
            <span className="text-sm text-muted-foreground">Página {filters.page} de {totalPages}</span>
            {filters.page < totalPages ? (
              <Link href={cartsHref(filters, { page: filters.page + 1 })} className={buttonVariants({ variant: "outline" })}>Próxima</Link>
            ) : <span aria-disabled="true" className={disabled}>Próxima</span>}
          </nav>
        </>
      )}
    </div>
  );
}

export default function CartsPage(props: Props) {
  return (
    <RequireOrg>
      <main className="space-y-2 p-6">
        <h1 className="text-2xl font-semibold">Carrinhos</h1>
        <Suspense fallback={<CartsSkeleton />}>
          <CartsContent {...props} />
        </Suspense>
      </main>
    </RequireOrg>
  );
}
