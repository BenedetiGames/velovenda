// VeloVenda · cria o pagamento no Mercado Pago (Checkout Pro) e devolve o link.
// Quem chama: o app, com o login do vendedor. O preço vem da tabela config,
// nunca do navegador. Segredo necessário: MP_ACCESS_TOKEN.
import { createClient } from 'npm:@supabase/supabase-js@2';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

function chaveServico(): string {
  try {
    const k = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') ?? '{}').default;
    if (k) return k;
  } catch { /* segue para a chave antiga */ }
  return Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
}

const PLANOS: Record<string, { nome: string; campo: string; parcelas: number }> = {
  mensal: { nome: 'Plano mensal', campo: 'preco_mensal', parcelas: 1 },
  anual: { nome: 'Plano anual', campo: 'preco_anual', parcelas: 12 },
  '2anos': { nome: 'Plano 2 anos', campo: 'preco_2anos', parcelas: 12 },
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ erro: 'Use POST.' }, 405);

  const supaUrl = Deno.env.get('SUPABASE_URL')!;
  const admin = createClient(supaUrl, chaveServico(), { auth: { persistSession: false, autoRefreshToken: false } });

  const jwt = (req.headers.get('Authorization') ?? '').replace(/^Bearer\s+/i, '');
  const { data: u, error: ue } = await admin.auth.getUser(jwt);
  if (ue || !u?.user) return json({ erro: 'Sua sessão expirou. Entre de novo.' }, 401);

  const { plano } = await req.json().catch(() => ({ plano: '' }));
  const P = PLANOS[String(plano)];
  if (!P) return json({ erro: 'Plano inválido.' }, 400);

  const mpToken = Deno.env.get('MP_ACCESS_TOKEN');
  if (!mpToken) return json({ erro: 'O pagamento ainda não foi configurado.' }, 503);

  const { data: cfg, error: ce } = await admin.from('config').select('preco_mensal,preco_anual,preco_2anos').single();
  if (ce || !cfg) return json({ erro: 'Não consegui ler os preços.' }, 500);
  const preco = Number((cfg as Record<string, unknown>)[P.campo]);

  const app = Deno.env.get('APP_URL') ?? 'https://benedetigames.github.io/velovenda/';
  const pref = {
    items: [{ id: `velovenda-${plano}`, title: `VeloVenda · ${P.nome}`, description: 'Assinatura do app VeloVenda',
      category_id: 'services', quantity: 1, currency_id: 'BRL', unit_price: preco }],
    payer: { email: u.user.email },
    external_reference: `${u.user.id}|${plano}`,
    metadata: { vendedor_id: u.user.id, plano },
    back_urls: { success: `${app}?pg=ok`, pending: `${app}?pg=pendente`, failure: `${app}?pg=falhou` },
    auto_return: 'approved',
    notification_url: `${supaUrl}/functions/v1/pagamento-webhook`,
    statement_descriptor: 'VELOVENDA',
    payment_methods: { installments: P.parcelas },
  };

  const r = await fetch('https://api.mercadopago.com/checkout/preferences', {
    method: 'POST',
    headers: { Authorization: `Bearer ${mpToken}`, 'Content-Type': 'application/json', 'X-Idempotency-Key': crypto.randomUUID() },
    body: JSON.stringify(pref),
  });
  const d = await r.json().catch(() => ({}));
  if (!r.ok || !d.init_point) {
    console.error('Mercado Pago recusou a preferência', r.status, JSON.stringify(d));
    return json({ erro: 'O Mercado Pago não aceitou o pedido agora. Tente de novo em instantes.' }, 502);
  }
  return json({ url: d.init_point, id: d.id });
});
