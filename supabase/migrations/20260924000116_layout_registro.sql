-- =============================================================================
-- SysConf - Layout: tipo de registro (arquivo EDI com varios registros)
-- Arquivo : supabase/migrations/20260924000116_layout_registro.sql
--
-- PROBLEMA: o arquivo EDI do fornecedor traz VARIOS tipos de registro no mesmo
-- arquivo:
--   010  cabecalho (cliente / ambiente / totais)
--   020  lista de corte (materia-prima)
--   030  peca / volume com etiqueta   <- e o que vira pedido
--
-- Sem filtrar o tipo, as linhas de 010 e 020 entram como pecas invalidas (ou o
-- layout precisa de `linha_minima` alto, que acaba descartando tambem as pecas).
--
-- SOLUCAO: coluna `registro` no layout_mapa com o prefixo que identifica a peca.
-- Vazio/NULL = todas as linhas viram peca (comportamento anterior, inalterado).
-- =============================================================================


-- -----------------------------------------------------------------------------
-- 1. COLUNA
-- -----------------------------------------------------------------------------
alter table public.layout_mapa add column if not exists registro varchar(6);

comment on column public.layout_mapa.registro is
    'Prefixo do tipo de registro que vira peca (ex.: 030). Vazio = todas as linhas.';


-- -----------------------------------------------------------------------------
-- 2. LEITURA (usada pela importacao)
--    `create or replace` nao muda o tipo de retorno: por isso o DROP.
-- -----------------------------------------------------------------------------
drop function if exists public.layout_da_fabrica(text, integer);

create or replace function public.layout_da_fabrica(p_token text, p_controle integer)
returns table (
    tipo          varchar,
    delimitador   varchar,
    linha_inicial integer,
    tem_cabecalho boolean,
    linha_minima  integer,
    registro      varchar,
    campos        jsonb,
    fixos         jsonb,
    derivados     jsonb
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
    v_sessao public.sessao := public.sessao_aberta(p_token);
begin
    return query
        select m.tipo,
               m.delimitador,
               m.linha_inicial,
               m.tem_cabecalho,
               m.linha_minima,
               m.registro,
               m.campos,
               m.fixos,
               m.derivados
        from public.layout_mapa m
        join public.layout l on l.controle = m.layout_controle
        where m.layout_controle = p_controle
          and l.empresa_id = v_sessao.empresa_id;
end;
$$;


-- -----------------------------------------------------------------------------
-- 3. GRAVACAO - mesmo contrato + p_registro (com default, o cliente antigo que
--    nao envia o parametro continua funcionando).
-- -----------------------------------------------------------------------------
drop function if exists public.layout_salvar(text, integer, text, text, integer, boolean, integer, jsonb, jsonb, jsonb);

create or replace function public.layout_salvar(
    p_token         text,
    p_controle      integer,
    p_tipo          text,
    p_delimitador   text,
    p_linha_inicial integer,
    p_tem_cabecalho boolean,
    p_linha_minima  integer,
    p_campos        jsonb,
    p_fixos         jsonb,
    p_derivados     jsonb,
    p_registro      text default null
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_sessao   public.sessao := public.sessao_aberta(p_token);
    v_tipo     text := coalesce(nullif(btrim(p_tipo), ''), 'delimitado');
    v_delim    text;
    v_linha    integer := coalesce(p_linha_inicial, 1);
    v_minima   integer := coalesce(p_linha_minima, 0);
    v_registro text := nullif(btrim(coalesce(p_registro, '')), '');
    v_campos   jsonb;
    v_fixos    jsonb;
    v_derivados jsonb;
    v_chave    text;
    v_regra    jsonb;
    v_id       bigint;
begin
    perform public.exigir_admin(v_sessao);

    if v_tipo not in ('delimitado', 'posicional') then
        raise exception 'Tipo de layout invalido: %', v_tipo;
    end if;

    if not exists (
        select 1 from public.layout l
        where l.controle = p_controle and l.empresa_id = v_sessao.empresa_id
    ) then
        raise exception 'Fabrica nao encontrada nesta empresa.' using errcode = 'P0002';
    end if;

    if v_linha < 1 or v_linha > 100 then
        raise exception 'A linha inicial deve ficar entre 1 e 100.';
    end if;
    if v_minima < 0 or v_minima > 4000 then
        raise exception 'O tamanho minimo da linha deve ficar entre 0 e 4000.';
    end if;
    if v_registro is not null and length(v_registro) > 6 then
        raise exception 'O tipo de registro deve ter no maximo 6 caracteres.';
    end if;

    if v_tipo = 'posicional' then
        /* no posicional o separador nao existe: guardamos ';' por preenchimento */
        v_delim := ';';
    else
        v_delim := case p_delimitador
                     when '\t'   then E'\t'
                     when 'tab'  then E'\t'
                     when 'TAB'  then E'\t'
                     else coalesce(nullif(btrim(p_delimitador), ''), ';')
                   end;
        if v_delim not in (';', ',', '|', E'\t') then
            raise exception 'Delimitador invalido. Use ponto e virgula, virgula, barra vertical ou TAB.';
        end if;
    end if;

    v_campos    := public.layout_campos_validar(v_tipo, p_campos);
    v_fixos     := public.layout_fixos_validar(p_fixos);
    v_derivados := public.layout_derivados_validar(p_derivados);

    /* o campo que serve de base para uma regra precisa existir no layout */
    for v_chave, v_regra in select * from jsonb_each(v_derivados) loop
        if not (v_campos ? (v_regra ->> 'de')) and not (v_derivados ? (v_regra ->> 'de')) then
            raise exception 'O campo "%" e montado a partir de "%", que nao esta no layout.',
                v_chave, v_regra ->> 'de';
        end if;
    end loop;

    insert into public.layout_mapa (
        empresa_id, layout_controle, tipo, delimitador, linha_inicial,
        tem_cabecalho, linha_minima, codificacao, registro, campos, fixos, derivados
    )
    values (
        v_sessao.empresa_id, p_controle, v_tipo, v_delim, v_linha,
        coalesce(p_tem_cabecalho, false), v_minima, 'UTF-8', v_registro,
        v_campos, v_fixos, v_derivados
    )
    on conflict (layout_controle) do update
        set tipo          = excluded.tipo,
            delimitador   = excluded.delimitador,
            linha_inicial = excluded.linha_inicial,
            tem_cabecalho = excluded.tem_cabecalho,
            linha_minima  = excluded.linha_minima,
            codificacao   = excluded.codificacao,
            registro      = excluded.registro,
            campos        = excluded.campos,
            fixos         = excluded.fixos,
            derivados     = excluded.derivados,
            atualizado_em = now()
    returning layout_mapa.id into v_id;

    return v_id;
end;
$$;


-- -----------------------------------------------------------------------------
-- 4. CAMPO `medidas` NO LAYOUT
--    Arquivo EDI do fornecedor traz as medidas da peca em zona propria
--    ("365#852#13#645#00", "665#308#185"). O campo e lido a parte e o app junta
--    na DESCRICAO ("P.P - PORTA LARGXALT 365x852x13x645x00").
--    So a lista de campos permitidos muda; o formato gravado e o mesmo.
-- -----------------------------------------------------------------------------
create or replace function public.layout_campos_validar(p_tipo text, p_campos jsonb)
returns jsonb
language plpgsql
immutable
as $$
declare
    v_permitidos text[] := array['ordcompra','cliente','pecliente','produto','descricao1',
                                 'qtde','etiqueta','volume','sequencia','medidas'];
    v_tipo  text := coalesce(nullif(btrim(p_tipo), ''), 'delimitado');
    v_chave text;
    v_valor jsonb;
    v_saida jsonb := '{}'::jsonb;
    v_pos   integer;
    v_len   integer;
begin
    if v_tipo not in ('delimitado', 'posicional') then
        raise exception 'Tipo de layout invalido: %', v_tipo;
    end if;
    if p_campos is null or jsonb_typeof(p_campos) <> 'object' then
        raise exception 'Mapa de colunas invalido.';
    end if;

    for v_chave, v_valor in select * from jsonb_each(p_campos) loop
        if not (v_chave = any (v_permitidos)) then
            raise exception 'Campo desconhecido no layout: %', v_chave;
        end if;
        if v_valor is null or v_valor = 'null'::jsonb then
            continue;
        end if;

        if v_tipo = 'posicional' then
            if jsonb_typeof(v_valor) <> 'object' then
                raise exception 'No layout posicional o campo % precisa de posicao e tamanho.', v_chave;
            end if;
            begin
                v_pos := (v_valor ->> 'pos')::integer;
                v_len := coalesce((v_valor ->> 'len')::integer, 0);
            exception when others then
                raise exception 'Posicao/tamanho invalido para o campo %.', v_chave;
            end;
            if v_pos is null or v_pos < 0 or v_pos > 2000 then
                raise exception 'Posicao fora do intervalo para o campo %: %', v_chave, v_pos;
            end if;
            if v_len is null or v_len < 0 or v_len > 2000 then
                raise exception 'Tamanho fora do intervalo para o campo %: %', v_chave, v_len;
            end if;
            v_saida := v_saida || jsonb_build_object(v_chave, jsonb_strip_nulls(jsonb_build_object(
                'pos', v_pos,
                'len', v_len,
                'zeros', (v_valor ->> 'zeros')::boolean
            )));
        else
            begin
                v_pos := (v_valor #>> '{}')::integer;
            exception when others then
                raise exception 'Coluna invalida para o campo %: %', v_chave, v_valor #>> '{}';
            end;
            if v_pos < 0 or v_pos > 500 then
                raise exception 'Coluna fora do intervalo para o campo %: %', v_chave, v_pos;
            end if;
            v_saida := v_saida || jsonb_build_object(v_chave, v_pos);
        end if;
    end loop;

    /* a etiqueta e a chave da conferencia: sem ela o layout nao serve */
    if not (v_saida ? 'etiqueta') then
        raise exception 'Escolha qual coluna do arquivo tem a ETIQUETA (codigo de barras).';
    end if;

    return v_saida;
end;
$$;

revoke all on function public.layout_campos_validar(text, jsonb) from public;


-- -----------------------------------------------------------------------------
-- 5. PERMISSOES (o DROP acima removeu os GRANTs)
-- -----------------------------------------------------------------------------
revoke all on function public.layout_da_fabrica(text, integer) from public;
revoke all on function public.layout_salvar(text, integer, text, text, integer, boolean, integer, jsonb, jsonb, jsonb, text) from public;

grant execute on function public.layout_da_fabrica(text, integer) to anon, authenticated;
grant execute on function public.layout_salvar(text, integer, text, text, integer, boolean, integer, jsonb, jsonb, jsonb, text) to anon, authenticated;

notify pgrst, 'reload schema';


-- -----------------------------------------------------------------------------
-- VERIFICACAO
-- -----------------------------------------------------------------------------
-- 1) a coluna existe:
--      select column_name, data_type from information_schema.columns
--       where table_schema='public' and table_name='layout_mapa' and column_name='registro';
-- 2) layout da Bentec (empresa do Novo Mundo) com os registros 030:
--      select layout_controle, tipo, linha_minima, registro from public.layout_mapa where layout_controle = 50;


-- -----------------------------------------------------------------------------
-- ROLLBACK
-- -----------------------------------------------------------------------------
-- alter table public.layout_mapa drop column if exists registro;
-- (recriar layout_da_fabrica/layout_salvar com a versao da migracao 00105)
