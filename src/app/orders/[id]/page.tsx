import Link from "next/link";
import { notFound } from "next/navigation";
import { getCurrentUser } from "@/lib/session";
import { getOrder } from "@/lib/store";
import { hasGuestOrder } from "@/lib/guest-orders";
import { findRecentOrder } from "@/lib/order-cookie";
import { formatPrice } from "@/lib/format";
import {
  ORDER_ACTION_LABELS,
  ORDER_REQUEST_CONFIRMATIONS,
  allowedRequest,
  orderActions,
} from "@/lib/order-actions";

export default async function OrderDetailPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ new?: string; request?: string }>;
}) {
  const { id } = await params;
  const { new: isNew, request } = await searchParams;
  const order = (await getOrder(id)) ?? (await findRecentOrder(id));
  if (!order) notFound();

  const user = await getCurrentUser();
  const isOwnedByUser =
    user && (order.userId === user.id || user.role === "admin");
  const isAccessibleAsGuest = !order.userId && (await hasGuestOrder(id));
  const isInRecentCookie = Boolean(await findRecentOrder(id));
  if (!isOwnedByUser && !isAccessibleAsGuest && !isInRecentCookie) notFound();

  const isGuestOrder = order.guestEmail != null && order.userId == null;
  const role = user?.role ?? null;
  const actions = orderActions(order.status, role);
  const requested = allowedRequest(request, order.status, role);

  return (
    <div className="mx-auto max-w-3xl px-4 py-8">
      {isNew === "1" && (
        <div
          data-testid="order-new-banner"
          className="mb-6 rounded bg-[color:var(--success)]/20 p-4 text-[color:var(--success)]"
        >
          🏒 Order placed! Confirmation ID {order.id}.
          {isGuestOrder && order.guestEmail && (
            <span className="block text-sm">
              Confirmation sent to <strong>{order.guestEmail}</strong>.
            </span>
          )}
        </div>
      )}
      {requested && (
        <div
          data-testid="order-request-banner"
          role="status"
          className="mb-6 rounded border border-[color:var(--accent)] bg-[color:var(--surface)] p-4 text-sm"
        >
          {ORDER_REQUEST_CONFIRMATIONS[requested]}
        </div>
      )}
      <h1 className="font-display text-3xl md:text-4xl" data-testid="order-id">
        Order {order.id}
      </h1>
      <div className="mt-1 text-sm text-[color:var(--muted)]">
        Placed {new Date(order.createdAt).toLocaleString()} · Status:{" "}
        <span
          className="font-semibold text-[color:var(--foreground)]"
          data-testid="order-status"
        >
          {order.status}
        </span>
        {isGuestOrder && (
          <span className="ml-2 rounded bg-[color:var(--surface-2)] px-2 py-0.5 text-xs font-bold uppercase tracking-wider">
            Guest order
          </span>
        )}
      </div>

      <section className="mt-6 rounded-lg border border-[color:var(--border)] bg-[color:var(--surface)] p-5">
        <h2 className="mb-3 font-bold">Items</h2>
        <ul className="divide-y divide-[color:var(--border)]" data-testid="order-lines">
          {order.lines.map((l) => (
            <li
              key={l.productId}
              data-testid={`order-line-${l.productId}`}
              className="flex justify-between py-2 text-sm"
            >
              <span>
                {l.quantity} × {l.name}
              </span>
              <span>{formatPrice(l.unitPriceCents * l.quantity, order.region)}</span>
            </li>
          ))}
        </ul>
        <div className="mt-4 space-y-1 text-sm">
          <div className="flex justify-between">
            <span className="text-[color:var(--muted)]">Subtotal</span>
            <span data-testid="order-subtotal">{formatPrice(order.subtotalCents, order.region)}</span>
          </div>
          {(order.discountCents ?? 0) > 0 && (
            <div className="flex justify-between">
              <span className="text-[color:var(--muted)]">Discount ({order.promoCode})</span>
              <span data-testid="order-discount">
                −{formatPrice(order.discountCents ?? 0, order.region)}
              </span>
            </div>
          )}
          <div className="flex justify-between">
            <span className="text-[color:var(--muted)]">Tax</span>
            <span data-testid="order-tax">{formatPrice(order.taxCents, order.region)}</span>
          </div>
          <div className="flex justify-between">
            <span className="text-[color:var(--muted)]">Shipping</span>
            <span data-testid="order-shipping">
              {order.shippingCents === 0 ? "FREE" : formatPrice(order.shippingCents, order.region)}
            </span>
          </div>
          <div className="flex justify-between border-t border-[color:var(--border)] pt-2 font-bold">
            <span>Total</span>
            <span data-testid="order-total">{formatPrice(order.totalCents, order.region)}</span>
          </div>
        </div>
      </section>

      <section className="mt-4 rounded-lg border border-[color:var(--border)] bg-[color:var(--surface)] p-5">
        <h2 className="mb-2 font-bold">Shipping</h2>
        <address className="not-italic text-sm text-[color:var(--muted)]" data-testid="order-ship-to">
          <span data-testid="order-ship-name">{order.shippingAddress.name}</span>
          <br />
          <span data-testid="order-ship-street">{order.shippingAddress.street}</span>
          <br />
          <span data-testid="order-ship-locality">
            {order.shippingAddress.city}, {order.shippingAddress.state}{" "}
            {order.shippingAddress.postalCode}
          </span>
          <br />
          <span data-testid="order-ship-country">{order.shippingAddress.country}</span>
        </address>
      </section>

      <section
        className="mt-4 rounded-lg border border-[color:var(--border)] bg-[color:var(--surface)] p-5"
        data-testid="order-actions"
      >
        <h2 className="mb-3 font-bold">Actions</h2>
        {actions.length === 0 ? (
          <p className="text-sm text-[color:var(--muted)]" data-testid="order-actions-none">
            No actions available for a cancelled order.
          </p>
        ) : (
          <div className="flex flex-wrap gap-3 text-sm">
            {actions.map((key) =>
              key === "receipt" ? (
                <a
                  key={key}
                  href={`/api/orders/${order.id}/receipt`}
                  download={`receipt-${order.id}.pdf`}
                  data-testid={`download-receipt-${order.id}`}
                  className="rounded bg-[color:var(--accent)] px-4 py-2 font-bold text-[color:var(--background)] hover:opacity-90"
                >
                  {ORDER_ACTION_LABELS.receipt}
                </a>
              ) : (
                <Link
                  key={key}
                  href={`/orders/${order.id}?request=${key}`}
                  data-testid={`order-action-${key}`}
                  className="rounded border border-[color:var(--border)] px-4 py-2 font-semibold hover:border-[color:var(--accent)]"
                >
                  {ORDER_ACTION_LABELS[key]}
                </Link>
              ),
            )}
          </div>
        )}
      </section>

      <div className="mt-6 flex flex-wrap items-center gap-4 text-sm">
        {user ? (
          <Link
            href="/orders"
            data-testid="order-back"
            className="text-[color:var(--muted)] hover:text-[color:var(--foreground)]"
          >
            ← Back to orders
          </Link>
        ) : (
          <Link
            href="/products"
            data-testid="order-keep-shopping"
            className="text-[color:var(--muted)] hover:text-[color:var(--foreground)]"
          >
            ← Keep shopping
          </Link>
        )}
      </div>
    </div>
  );
}
