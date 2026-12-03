// Embedded Orders lets Coinbase collect verification inside checkout.
export function buildGuestApplePayOrder(input: {
  amount: string;
  amountKind: 'fiat' | 'crypto';
  address: string;
  partnerUserRef: string;
  attemptID: string;
  clientIp: string;
  quote: boolean;
}) {
  return {
    destinationAddress: input.address,
    destinationNetwork: 'base',
    purchaseCurrency: 'USDC',
    paymentCurrency: 'USD',
    paymentMethod: 'GUEST_CHECKOUT_APPLE_PAY',
    ...(input.amountKind === 'fiat' ? { paymentAmount: input.amount } : { purchaseAmount: input.amount }),
    partnerUserRef: input.partnerUserRef,
    partnerOrderRef: input.attemptID,
    clientIp: input.clientIp,
    isQuote: input.quote,
  };
}
