// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

/**
 * Checkout client — billing dialog on the subscription page, then the
 * Paddle/Razorpay overlay. The dialog is in the browser's top layer, above
 * anything a payment SDK can draw, so it closes before the overlay opens.
 *
 * This script never creates a transaction. The seat form does that server-side,
 * and the session it hands back is embedded in the page beside the total that
 * same call quoted — so the overlay opens the very transaction whose number the
 * buyer just read. A fetch here that created a second one would be a second
 * price.
 */
import { initializePaddle, type Paddle } from "@paddle/paddle-js";
import { resolvedScheme } from "../scheme.js";

type CheckoutPlan = {
  id: string;
  label: string;
  recurring: boolean;
  trial: boolean;
  workerLimit: number;
  displayPrice: number;
  chargePrice: number;
  discountLabel?: string;
};

type WizardData = {
  email: string;
  plan: CheckoutPlan;
  detectedCountry: string | null;
  gateway: "paddle" | "razorpay";
  readiness: Record<string, Record<string, boolean>>;
  seats: number;
  maxSeats: number;
  orderSeats: number | null;
};

type PaddleSession = {
  provider: "paddle";
  transactionId: string;
  clientToken: string;
  environment: "sandbox" | "production";
  customerAuthToken?: string;
};

type RazorpaySession = {
  provider: "razorpay";
  keyId: string;
  subscriptionId: string;
  shortUrl?: string;
  callbackUrl?: string;
  planId?: string;
};

type CheckoutSession = PaddleSession | RazorpaySession;

declare global {
  interface Window {
    Razorpay?: new (options: Record<string, unknown>) => {
      open(): void;
      on(event: string, cb: (response: Record<string, unknown>) => void): void;
    };
  }
}

/** What `initializePaddle` would fetch. Fetched here first because that loader
 *  remembers a failure for the life of the page, so no retry could succeed. */
const PADDLE_CHECKOUT_SDK = "https://cdn.paddle.com/paddle/v2/paddle.js";
const RAZORPAY_CHECKOUT_SDK = "https://checkout.razorpay.com/v1/checkout.js";

const RAZORPAY_CARD_ONLY_CONFIG = {
  display: {
    blocks: {
      cards_only: {
        name: "Pay via Card",
        instruments: [{ method: "card" }],
      },
    },
    sequence: ["block.cards_only"],
    preferences: { show_default_blocks: false },
  },
};

let paddleInstance: Paddle | undefined;

function loadScript(src: string): Promise<void> {
  return new Promise((resolve, reject) => {
    if (document.querySelector(`script[src="${src}"]`)) {
      resolve();
      return;
    }
    const s = document.createElement("script");
    s.src = src;
    s.onload = () => resolve();
    s.onerror = () => {
      // Left in place, the dead tag would pass for a loaded one on the next try.
      s.remove();
      reject(new Error(`failed to load ${src}`));
    };
    document.head.appendChild(s);
  });
}

function readJson<T>(id: string): T | null {
  const el = document.getElementById(id);
  if (!el?.textContent) return null;
  try {
    return JSON.parse(el.textContent) as T;
  } catch {
    return null;
  }
}

function initCheckout(data: WizardData, session: CheckoutSession | null) {
  const plan = data.plan;
  let gateway = session?.provider ?? data.gateway;

  const params = new URLSearchParams(window.location.search);
  if (params.get("payment") === "success") {
    window.location.replace("/dashboard?purchase=success");
    return;
  }

  const btnPay = document.getElementById("btn-pay") as HTMLButtonElement;
  const btnReview = document.getElementById("btn-review") as HTMLButtonElement;
  const seatsInput = document.getElementById("seats-input") as HTMLInputElement;
  const seatForm = document.getElementById("seat-form") as HTMLFormElement;
  const seatCountry = document.getElementById("seat-country") as HTMLInputElement;
  const countrySelect = document.getElementById("billing-country") as HTMLSelectElement;
  const summaryDue = document.getElementById("summary-due")!;
  const footerDue = document.getElementById("footer-due")!;
  const totalNote = document.getElementById("summary-total-note")!;
  const btnRetry = document.getElementById("checkout-retry") as HTMLButtonElement;
  const dialog = document.getElementById("checkout-modal") as HTMLDialogElement;
  const payLabel = btnPay.textContent;
  const seatControls = [
    seatsInput,
    document.getElementById("seats-dec") as HTMLButtonElement,
    document.getElementById("seats-inc") as HTMLButtonElement,
  ];

  function gatewayReady(gw: string, planId: string): boolean {
    const byPlan = data.readiness[gw];
    return byPlan !== undefined && byPlan[planId] === true;
  }

  /** Mirrors the server's `anyCheckoutReady`. Recomputed here rather than read
   *  off the button's initial `disabled`, which also covers "no order yet" and
   *  would make the first quote look like a misconfigured deployment. */
  const checkoutAvailable = Object.values(data.readiness).some((byPlan) =>
    Object.values(byPlan).some((ready) => ready)
  );

  function clampSeats(value: number): number {
    if (!Number.isFinite(value)) return 1;
    return Math.min(Math.max(Math.trunc(value), 1), data.maxSeats);
  }

  /** A total belongs to the seat count it was quoted for. The moment the two
   *  disagree the number on screen is about a transaction the buyer no longer
   *  wants, so it goes away together with the button that would pay it. */
  function syncSeatSelection() {
    const seats = clampSeats(Number.parseInt(seatsInput.value, 10));
    seatsInput.value = String(seats);
    const quoted = session !== null && data.orderSeats === seats;
    btnPay.disabled = !quoted || !checkoutAvailable;
    btnReview.textContent = quoted ? "Update total" : "Review order";
    if (!quoted) {
      // Retrying would press the pay button this just shut.
      hideStatus();
      summaryDue.textContent = "—";
      footerDue.textContent = "—";
      totalNote.textContent = "Your total is quoted when you review the order.";
    }
  }

  function setCountryInvalid(invalid: boolean) {
    if (invalid) countrySelect.setAttribute("aria-invalid", "true");
    else countrySelect.removeAttribute("aria-invalid");
    countrySelect.setAttribute(
      "aria-describedby",
      invalid ? "billing-country-problem" : "billing-country-helper"
    );
  }

  countrySelect.addEventListener("change", () => {
    const code = countrySelect.value;
    seatCountry.value = code;
    setCountryInvalid(false);
    if (!code) return;
    fetch("/billing/confirm-country", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ country: code }),
    })
      .then((res) => res.json())
      .then((body: { provider?: string }) => {
        if (body.provider === "paddle" || body.provider === "razorpay") {
          gateway = body.provider;
        }
      })
      .catch(() => {});
  });

  if (data.detectedCountry && countrySelect.value !== data.detectedCountry) {
    countrySelect.value = data.detectedCountry;
    gateway = data.gateway;
  }
  seatCountry.value = countrySelect.value;

  document.getElementById("seats-dec")!.addEventListener("click", () => {
    seatsInput.value = String(clampSeats(Number.parseInt(seatsInput.value, 10) - 1));
    syncSeatSelection();
  });
  document.getElementById("seats-inc")!.addEventListener("click", () => {
    seatsInput.value = String(clampSeats(Number.parseInt(seatsInput.value, 10) + 1));
    syncSeatSelection();
  });
  seatsInput.addEventListener("change", syncSeatSelection);

  // A refusal is about the count that was sent, so it goes once that changes.
  function clearSeatError() {
    const field = seatsInput.closest(".cds--number")!;
    if (!field.hasAttribute("data-invalid")) return;
    field.removeAttribute("data-invalid");
    seatsInput.removeAttribute("data-invalid");
    seatsInput.removeAttribute("aria-invalid");
    seatsInput.setAttribute("aria-describedby", "seats-input-helper");
  }
  for (const id of ["seats-dec", "seats-inc"]) {
    document.getElementById(id)!.addEventListener("click", clearSeatError);
  }
  seatsInput.addEventListener("input", clearSeatError);

  seatForm.addEventListener("submit", () => {
    btnReview.disabled = true;
    btnReview.textContent = "Getting your total…";
  });
  // Back can bring this page out of the browser's cache mid-submit or mid-payment.
  window.addEventListener("pageshow", (ev) => {
    if (ev.persisted) setPayBusy(false);
  });

  function showStatus(kind: "closed" | "failed", msg: string) {
    hideStatus();
    document.getElementById(`checkout-${kind}-text`)!.textContent = msg;
    const box = document.getElementById(`checkout-${kind}`)!;
    box.hidden = false;
    box.scrollIntoView({ block: "nearest" });
  }

  function hideStatus() {
    document.getElementById("checkout-closed")!.hidden = true;
    document.getElementById("checkout-failed")!.hidden = true;
    btnRetry.hidden = true;
  }

  function setPayBusy(busy: boolean) {
    btnPay.textContent = busy ? "Opening payment…" : payLabel;
    // The order being opened is the one on screen; it must stay that way.
    for (const control of seatControls) control.disabled = busy;
    btnReview.disabled = busy || !checkoutAvailable;
    if (busy) btnPay.disabled = true;
    else syncSeatSelection();
  }

  function redirectSuccess() {
    window.location.href = "/dashboard?purchase=success";
  }

  /** The markup ships the dialog open but not modal, so it works before this
   *  runs. Making it modal traps focus; whoever got there first keeps theirs. */
  function showDialog() {
    if (dialog.matches(":modal")) return;
    const active = document.activeElement as HTMLElement | null;
    if (dialog.open) dialog.close();
    dialog.showModal();
    if (active && dialog.contains(active)) active.focus();
  }

  // Escape leaves the way the close link does: there is no page behind to use.
  dialog.addEventListener("cancel", (ev) => {
    ev.preventDefault();
    dialog.querySelector<HTMLAnchorElement>("[data-dialog-close]")!.click();
  });

  /** Razorpay keeps its window up after a declined card, for another try. The
   *  dialog comes back underneath, out of the top layer and without taking
   *  focus, so it is there however that window ends. */
  function restoreUnderOverlay(msg: string) {
    setPayBusy(false);
    dialog.setAttribute("open", "");
    showStatus("failed", msg);
    btnRetry.hidden = false;
  }

  /** Back from the overlay without a payment. Focus lands on the way to try
   *  again, which also brings the message above it into view. */
  function returnToDialog(kind: "closed" | "failed", msg: string) {
    setPayBusy(false);
    showDialog();
    showStatus(kind, msg);
    btnRetry.hidden = false;
    btnRetry.focus();
  }

  /** Razorpay injects its backdrop after open(); patch it into a translucent
   *  blur of the page's own scheme. A pair rather than a literal: the element
   *  is a body child, so it inherits the html `color-scheme` and resolves the
   *  right half itself. */
  function patchRazorpayBackdrop() {
    const apply = () => {
      for (const el of document.querySelectorAll<HTMLElement>(".razorpay-backdrop")) {
        el.style.background = "light-dark(rgb(255 255 255 / 55%), rgb(9 9 11 / 55%))";
        el.style.backdropFilter = "blur(8px)";
        el.style.setProperty("-webkit-backdrop-filter", "blur(8px)");
      }
    };
    apply();
    const obs = new MutationObserver(apply);
    obs.observe(document.body, { childList: true, subtree: true });
    window.setTimeout(() => obs.disconnect(), 10_000);
  }

  function beginPaymentOverlay() {
    dialog.close();
    patchRazorpayBackdrop();
  }

  async function openRazorpaySession(rzpSession: RazorpaySession) {
    if (!window.Razorpay) await loadScript(RAZORPAY_CHECKOUT_SDK);
    if (!window.Razorpay) throw new Error("Razorpay checkout SDK failed to load");
    let failure: string | null = null;

    beginPaymentOverlay();

    const options: Record<string, unknown> = {
      key: rzpSession.keyId,
      name: "antgrid",
      description: rzpSession.planId || plan.id,
      prefill: { email: data.email },
      theme: { color: "#0f62fe" },
      config: RAZORPAY_CARD_ONLY_CONFIG,
      redirect: false,
      ...(rzpSession.callbackUrl ? { callback_url: rzpSession.callbackUrl } : {}),
      modal: {
        ondismiss: () => {
          if (failure) returnToDialog("failed", failure);
          else returnToDialog("closed", "Checkout closed.");
        },
      },
      // Subscriptions provision from the webhook, so the client only redirects.
      handler: () => redirectSuccess(),
      subscription_id: rzpSession.subscriptionId,
    };

    const rzp = new window.Razorpay(options);
    rzp.on("payment.failed", (response) => {
      const err = response.error as { description?: string } | undefined;
      failure = err?.description || "Payment failed.";
      restoreUnderOverlay(failure);
    });
    rzp.open();
  }

  async function openPaddleSession(paddleSession: PaddleSession) {
    if (!paddleInstance) {
      await loadScript(PADDLE_CHECKOUT_SDK);
      // The overlay draws outside our stylesheet, so it is told the scheme the
      // page is showing. Read once, when the instance is memoised: a scheme
      // change mid-checkout leaves the overlay on the old one until reload.
      paddleInstance = await initializePaddle({
        token: paddleSession.clientToken,
        environment: paddleSession.environment,
        checkout: {
          settings: { displayMode: "overlay", theme: resolvedScheme(), locale: "en", variant: "one-page" },
        },
        eventCallback: (event) => {
          if (event.name === "checkout.completed") redirectSuccess();
          if (event.name === "checkout.closed" && event.data?.status !== "completed") {
            returnToDialog("closed", "Checkout closed.");
          }
        },
      });
    }
    if (!paddleInstance) throw new Error("Paddle checkout SDK failed to initialize");

    beginPaymentOverlay();

    // customerAuthToken and customer.email are mutually exclusive in Paddle.js.
    if (paddleSession.customerAuthToken) {
      paddleInstance.Checkout.open({
        transactionId: paddleSession.transactionId,
        customerAuthToken: paddleSession.customerAuthToken,
      });
    } else {
      const openOpts: { transactionId: string; customer?: { email: string } } = {
        transactionId: paddleSession.transactionId,
      };
      if (data.email) openOpts.customer = { email: data.email };
      paddleInstance.Checkout.open(openOpts);
    }
  }

  async function openCheckout() {
    if (!session) return;
    setPayBusy(true);
    hideStatus();
    try {
      gateway = session.provider;
      if (session.provider === "razorpay") await openRazorpaySession(session);
      else await openPaddleSession(session);
    } catch (e) {
      console.error("[checkout] could not open payment", e);
      returnToDialog("failed", "Couldn't open the payment window. Check your connection and try again.");
    }
  }

  btnPay.addEventListener("click", () => {
    if (!countrySelect.value) {
      setCountryInvalid(true);
      countrySelect.focus();
      return;
    }
    if (!gatewayReady(gateway, plan.id)) {
      showStatus(
        "failed",
        gateway === "razorpay"
          ? "Razorpay is not configured for this plan."
          : "Paddle is not configured for this plan."
      );
      return;
    }
    void openCheckout();
  });

  btnRetry.addEventListener("click", () => btnPay.click());

  showDialog();
  // Bound after the dialog is up: opening it moves focus off the select.
  countrySelect.addEventListener("blur", () => {
    if (!countrySelect.value) setCountryInvalid(true);
  });
  syncSeatSelection();
}

const wizard = readJson<WizardData>("checkout-wizard-data");
if (wizard) {
  initCheckout(wizard, readJson<CheckoutSession>("checkout-session-data"));
}
