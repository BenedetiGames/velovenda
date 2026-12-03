// VeloVenda · recebe o aviso do Mercado Pago e libera o acesso.
// Não confia no conteúdo do aviso: busca a order (ou o pagamento) na API do
// Mercado Pago com o token da conta e só processa se estiver paga. Processar o
// mesmo pagamento de novo não duplica nada (mp_payment_id é único).
// Segredos: MP_ACCESS_TOKEN (obrigatório) e MP_WEBHOOK_SECRET (opcional,
// confere a assinatura x-signature quando o Mercado Pago a envia).
// O app também chama esta função quando o vendedor volta do checkout (com o
// order_id), para não depender só do aviso: por isso responde CORS.
import { createClient } from 'npm:@supabase/supabase-js@2';

function chaveServico(): string {
  try {
    const k = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') ?? '{}').default;
    if (k) return k;
  } catch { /* segue para a chave antiga */ }
  return Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
}

async function assinaturaValida(xSig: string, xReq: string | null, dataId: string, segredo: string) {
  const partes: Record<string, string> = {};
  for (const p of xSig.split(',')) { const [k, v] = p.split('='); if (k && v) partes[k.trim()] = v.trim(); }
  if (!partes.ts || !partes.v1) return false;
  let manifesto = dataId ? `id:${dataId.toLowerCase()};` : '';
  if (xReq) manifesto += `request-id:${xReq};`;
  manifesto += `ts:${partes.ts};`;
  const chave = await crypto.subtle.importKey('raw', new TextEncoder().encode(segredo), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = new Uint8Array(await crypto.subtle.sign('HMAC', chave, new TextEncoder().encode(manifesto)));
  const hex = Array.from(sig, (b) => b.toString(16).padStart(2, '0')).join('');
  return hex === partes.v1;
}

const MEIO: Record<string, string> = { bank_transfer: 'pix', pix: 'pix', credit_card: 'cartao', debit_card: 'debito', ticket: 'boleto', account_money: 'saldo MP' };
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const resp = (t: string, status = 200) => new Response(t, { status, headers: CORS });

async function consultar(caminho: string, token: string) {
  const r = await fetch(`https://api.mercadopago.com${caminho}`, { headers: { Authorization: `Bearer ${token}` } });
  // 400/404 = id que não existe nesta conta (ex.: aviso de teste com id 1): responde 200 para não ficar reenviando.
  // Token errado (401/403) continua sendo erro, para o Mercado Pago reenviar depois.
  if (r.status === 400 || r.status === 404) return { naoExiste: true };
  if (!r.ok) throw new Error('Mercado Pago respondeu ' + r.status);
  return { dados: await r.json() };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return resp('ok');
  const url = new URL(req.url);
  const corpo = await req.json().catch(() => ({} as Record<string, any>));
  const tipo = url.searchParams.get('type') ?? url.searchParams.get('topic') ?? corpo.type ?? corpo.topic;
  const idQuery = url.searchParams.get('data.id') ?? url.searchParams.get('id');
  const id = String(idQuery ?? corpo?.data?.id ?? '');
  if ((tipo !== 'order' && tipo !== 'payment') || !id) return resp('ignorado');

  const segredo = Deno.env.get('MP_WEBHOOK_SECRET');
  const xSig = req.headers.get('x-signature');
  if (segredo && xSig && !(await assinaturaValida(xSig, req.headers.get('x-request-id'), idQuery ?? '', segredo))) {
    console.warn('assinatura x-signature não confere', id);
    return resp('assinatura inválida', 401);
  }

  const token = Deno.env.get('MP_ACCESS_TOKEN');
  if (!token) return resp('sem MP_ACCESS_TOKEN', 500);

  // ref = "vendedor_plano"; só segue se o Mercado Pago confirmar que foi pago
  let ref = '', valor = 0, meio: string | null = null, mpId = '';
  try {
    if (tipo === 'order') {
      const c = await consultar(`/v1/orders/${encodeURIComponent(id)}`, token);
      if (c.naoExiste) return resp('order não encontrada');
      const o = c.dados;
      if (o.status !== 'processed') return resp('status ' + o.status);
      const pg = (o.transactions?.payments ?? []).find((x: any) => x.status === 'processed') ?? o.transactions?.payments?.[0];
      ref = String(o.external_reference ?? '');
      valor = Number(o.total_paid_amount ?? pg?.paid_amount ?? pg?.amount ?? o.total_amount);
      meio = pg?.payment_method?.type ?? pg?.payment_method?.id ?? null;
      mpId = String(o.id);
    } else {
      const c = await consultar(`/v1/payments/${encodeURIComponent(id)}`, token);
      if (c.naoExiste) return resp('pagamento não encontrado');
      const p = c.dados;
      if (p.status !== 'approved') return resp('status ' + p.status);
      ref = String(p.external_reference ?? '');
      valor = Number(p.transaction_amount);
      meio = p.payment_type_id ?? null;
      mpId = String(p.id);
    }
  } catch (e) {
    console.error('consulta ao Mercado Pago', e);
    return resp('erro ao consultar o Mercado Pago', 500);
  }

  const [vendedor, plano] = ref.split(/[_|]/);
  if (!/^[0-9a-f-]{36}$/i.test(vendedor ?? '') || !['mensal', 'anual', '2anos'].includes(plano) || !(valor > 0)) {
    console.warn('pagamento aprovado sem referência do VeloVenda', id, ref);
    return resp('não é do VeloVenda');
  }

  const admin = createClient(Deno.env.get('SUPABASE_URL')!, chaveServico(), { auth: { persistSession: false, autoRefreshToken: false } });
  const { error } = await admin.rpc('processar_pagamento', {
    p_vendedor: vendedor, p_plano: plano, p_valor: valor, p_meio: (meio && MEIO[meio]) ?? meio, p_mp_id: mpId,
  });
  if (error) { console.error('processar_pagamento', error); return resp('erro ao gravar', 500); }
  return resp('ok');
});
