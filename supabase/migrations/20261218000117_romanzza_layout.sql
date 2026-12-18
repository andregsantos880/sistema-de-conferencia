-- =============================================================================
-- SysConf - Layout ROMANZZA (arquivo de carga NOVO, com cabecalho)
-- Arquivo : supabase/migrations/20261218000117_romanzza_layout.sql
--
-- A Romanzza trocou o arquivo de carga (gerado em 17/12/2026). O arquivo novo
-- tem CABECALHO e 14 colunas:
--
--   0 PDV | 1 OC | 2 NOTA FISCAL | 3 DESCRICAO | 4 COD BARRAS | 5 TOTAL VOLUME |
--   6 CNPJ | 7 ESTABELECIMENTO | 8 CIDADE | 9 UF | 10 LIDO | 11 COD ITEM |
--   12 COD ITEM FILHO | 13 MASCARA
--
-- O layout gravado ate agora era do formato ANTERIOR (sem cabecalho, produto na
-- coluna 2 e qtde na 5). Com o arquivo novo ele lia errado:
--   * a linha de cabecalho virava peca (o layout nao pulava o cabecalho);
--   * produto = NOTA FISCAL (coluna 2) em vez de COD ITEM (coluna 11);
--   * qtde = TOTAL VOLUME (coluna 5) em vez de 1 peca por etiqueta;
--   * cliente ficava sempre "NAO INFORMADO" (fixo) em vez de ESTABELECIMENTO (7).
--
-- MAPA NOVO:
--   ordcompra  <- OC .............. coluna 1
--   cliente    <- ESTABELECIMENTO . coluna 7
--   pecliente  <- PDV ............. coluna 0
--   produto    <- COD ITEM ........ coluna 11
--   descricao1 <- DESCRICAO ....... coluna 3
--   etiqueta   <- COD BARRAS ...... coluna 4
--   qtde   = 1 (FIXO): cada linha e UMA etiqueta; o arquivo nao traz quantidade
--   volume = 1 (FIXO): "TOTAL VOLUME" (coluna 5) e o total de volumes da OC,
--                      nao o volume daquela peca (o arquivo nao traz o indice)
--
-- A etiqueta (arquivo de etiqueta) imprime o mesmo COD BARRAS: ex. 0071013571 ->
-- "Ped:121506 ... OC:3493" que bate com PDV e OC da linha do arquivo de carga.
--
-- COMO APLICAR: Supabase Dashboard -> SQL Editor -> colar TODO este arquivo -> Run.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- 1. CATALOGO (semente para empresa nova / fabrica sem layout)
-- -----------------------------------------------------------------------------
insert into public.catalogo_layout (
    nome_normalizado, tipo, delimitador, linha_inicial, tem_cabecalho, linha_minima,
    campos, fixos, derivados, atualizado_em
)
values (
    public.normalizar_nome_fabrica('Romanzza'),
    'delimitado',
    ';',
    1,
    true,
    0,
    '{
        "pecliente":  0,
        "ordcompra":  1,
        "descricao1": 3,
        "etiqueta":   4,
        "cliente":    7,
        "produto":   11
     }'::jsonb,
    '{"qtde": 1, "volume": 1}'::jsonb,
    '{}'::jsonb,
    now()
)
on conflict (nome_normalizado) do update
    set tipo          = excluded.tipo,
        delimitador   = excluded.delimitador,
        linha_inicial = excluded.linha_inicial,
        tem_cabecalho = excluded.tem_cabecalho,
        linha_minima  = excluded.linha_minima,
        campos        = excluded.campos,
        fixos         = excluded.fixos,
        derivados     = excluded.derivados,
        atualizado_em = now();


-- -----------------------------------------------------------------------------
-- 2. MAPAS JA CONFIGURADOS
--    Atualiza somente o layout do formato antigo (produto=2 e qtde=5) — um mapa
--    ajustado a mao para outro formato fica como esta.
-- -----------------------------------------------------------------------------
update public.layout_mapa m
   set tipo           = 'delimitado',
       delimitador    = ';',
       linha_inicial  = 1,
       tem_cabecalho  = true,
       linha_minima   = 0,
       registro       = null,
       campos         = '{
            "pecliente":  0,
            "ordcompra":  1,
            "descricao1": 3,
            "etiqueta":   4,
            "cliente":    7,
            "produto":   11
         }'::jsonb,
       fixos          = '{"qtde": 1, "volume": 1}'::jsonb,
       derivados      = '{}'::jsonb,
       atualizado_em  = now()
  from public.layout l
 where l.controle = m.layout_controle
   and l.empresa_id = m.empresa_id
   and public.normalizar_nome_fabrica(l.nome) = public.normalizar_nome_fabrica('Romanzza')
   and m.campos ->> 'produto' = '2'
   and m.campos ->> 'qtde' = '5';


-- -----------------------------------------------------------------------------
-- 3. FABRICAS ROMANZZA SEM LAYOUT (empresas novas, catalogo do autocadastro)
-- -----------------------------------------------------------------------------
do $aplicar$
declare
    r record;
begin
    for r in
        select distinct e.id as empresa_id
          from public.layout l
          join public.empresa e on e.id = l.empresa_id
         where public.normalizar_nome_fabrica(l.nome) = public.normalizar_nome_fabrica('Romanzza')
    loop
        perform public.aplicar_layout_catalogo(r.empresa_id);
    end loop;
end;
$aplicar$;

notify pgrst, 'reload schema';


-- -----------------------------------------------------------------------------
-- VERIFICACAO (rodar depois de aplicar)
-- -----------------------------------------------------------------------------
-- -- 1) o catalogo da Romanzza ficou com o mapa novo:
-- select tipo, delimitador, tem_cabecalho, campos, fixos
--   from public.catalogo_layout
--  where nome_normalizado = public.normalizar_nome_fabrica('Romanzza');
--
-- -- 2) o mapa da empresa (controle 12 = Romanzza na novomundo):
-- select l.empresa_id, l.controle, l.nome, m.tem_cabecalho, m.campos, m.fixos
--   from public.layout l
--   left join public.layout_mapa m on m.layout_controle = l.controle
--  where public.normalizar_nome_fabrica(l.nome) = public.normalizar_nome_fabrica('Romanzza')
--  order by l.empresa_id;
