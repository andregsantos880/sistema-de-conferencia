-- =============================================================================
-- SysConf - ISOLAMENTO ENTRE EMPRESAS: fechar as funcoes internas + amarrar a
--           sessao x usuario + estagios para empresa nova + limpeza do teste
-- Arquivo : supabase/migrations/20260923000115_isolamento_empresas.sql
--
-- O QUE FOI ENCONTRADO (auditoria de 23/09/2026, com a chave PUBLICA do site):
--
--   1) FUNCOES INTERNAS ESTAVAM ABERTAS NA API. O PostgreSQL concede EXECUTE a
--      PUBLIC em TODA funcao nova; como o PostgREST atende como `anon`, quem
--      tinha a chave publishable (que vai no bundle do navegador) conseguia:
--         . local_aplicar(p_empresa_id, ...)        -> escreve local de QUALQUER empresa
--         . criar_fabricas_padrao(p_empresa_id)     -> cria fabricas em QUALQUER empresa
--         . log_gravar(p_empresa_id, ...)           -> grava log em QUALQUER empresa
--         . logs_limpar_antigos(p_empresa_id, ...)  -> APAGA logs de QUALQUER empresa
--      Testado: as quatro responderam 200 (as duas ultimas de leitura apenas).
--
--   2) A EMPRESA DA SESSAO E A EMPRESA DO USUARIO ERAM INDEPENDENTES.
--      `sessao_atual` (usada a cada carga de pagina) resolve a empresa pelo
--      USUARIO; todas as telas usam a empresa gravada na SESSAO. Se as duas
--      divergirem (usuario movido de empresa, sessao antiga), o topo mostra uma
--      empresa e as telas mostram os dados da outra.
--
--   3) EMPRESA NOVA NAO RECEBIA OS ESTAGIOS (o seed da 00111 so pegou as
--      empresas que existiam na epoca).
--
--   4) LIMPEZA: a propria auditoria chamou `criar_fabricas_padrao(1)` e
--      `log_gravar(...)` para provar o item 1, o que criou 14 fabricas e 1 linha
--      de log na empresa 1 (novomundo). Este arquivo DESFAZ isso.
--
-- COMO APLICAR: Supabase Dashboard -> SQL Editor -> colar TODO este arquivo -> Run.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- A) O QUE NASCER DAQUI PRA FRENTE JA VEM FECHADO
--    (sem isso, a proxima funcao criada no SQL Editor fica exposta de novo)
-- -----------------------------------------------------------------------------
alter default privileges in schema public revoke execute on functions from public;


-- -----------------------------------------------------------------------------
-- B) SESSAO SO VALE PARA A EMPRESA DO USUARIO
-- -----------------------------------------------------------------------------
create or replace function public.sessao_aberta(p_token text)
returns public.sessao
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_sessao public.sessao;
begin
    if p_token is null or btrim(p_token) = '' then
        raise exception 'Sessao nao informada. Entre novamente.' using errcode = 'P0002';
    end if;

    if btrim(p_token) !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
        raise exception 'Sessao invalida. Entre novamente.' using errcode = 'P0002';
    end if;

    /*
     * A trava de isolamento: a empresa da SESSAO tem que ser a empresa ATUAL do
     * usuario e a empresa tem que estar ativa. Assim `v_sessao.empresa_id` (que
     * todas as telas usam) e sempre a empresa do usuario logado — nao existe
     * caminho para o app mostrar a empresa A no topo e os dados da B na tela.
     */
    select s.* into v_sessao
    from public.sessao s
    join public.usuario u on u.id = s.usuario_id
    join public.empresa e on e.id = s.empresa_id
    where s.token = btrim(p_token)::uuid
      and s.ativo
      and s.expira_em > now()
      and u.ativo
      and e.ativo = 1
      and u.empresa_id = s.empresa_id;

    if not found then
        raise exception 'Sessao expirada ou empresa inativa. Entre novamente.' using errcode = 'P0002';
    end if;

    return v_sessao;
end;
$$;

/* sessoes antigas que ficaram apontando para outra empresa do usuario */
update public.sessao s
   set ativo = false
 where not exists (
       select 1 from public.usuario u
        where u.id = s.usuario_id and u.empresa_id = s.empresa_id
 );

/* `sessao_atual` devolve a empresa da SESSAO (mesma que as RPCs usam) */
create or replace function public.sessao_atual(p_token text)
returns table (
    id           bigint,
    login        varchar,
    nome         varchar,
    perfil       varchar,
    empresa_id   bigint,
    empresa_slug varchar,
    empresa_nome varchar,
    token        uuid
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_sessao public.sessao;
begin
    v_sessao := public.sessao_aberta(p_token);

    return query
        select u.id, u.login, u.nome, coalesce(u.perfil, 'OPERADOR')::varchar,
               e.id, e.slug, e.nome, v_sessao.token
        from public.usuario u
        join public.empresa e on e.id = v_sessao.empresa_id
        where u.id = v_sessao.usuario_id and u.ativo;
end;
$$;


-- -----------------------------------------------------------------------------
-- C) ALLOW-LIST: fechar TUDO e reabrir so o que o app chama (RPCs da API)
-- -----------------------------------------------------------------------------
do $fechar$
declare
    r record;
begin
    for r in
        select p.oid::regprocedure as assinatura
          from pg_proc p
          join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'public'
    loop
        execute format('revoke all on function %s from public, anon, authenticated', r.assinatura);
    end loop;
end;
$fechar$;

do $abrir$
declare
    /* Toda RPC que o app web chama (web/src/lib/api.ts). Nada fora desta lista
       pode ser chamado pela API — inclusive as engrenagens internas. */
    v_api text[] := array[
        'empresa_por_slug', 'empresas_publicas', 'login_usuario', 'registrar_empresa',
        'sessao_atual', 'sair_usuario', 'empresa_dados', 'empresa_atualizar',
        'fabricas_listar', 'boxes_listar', 'pedidos_listar', 'pedido_status_id',
        'pedido_status_etiquetas', 'pedidos_inserir', 'buscar_valores', 'buscar_pedidos_filtro',
        'usuarios_listar', 'usuario_criar', 'usuario_atualizar', 'usuario_excluir',
        'fabricas_admin', 'fabrica_criar', 'fabrica_atualizar', 'fabrica_excluir',
        'layout_da_fabrica', 'layout_salvar', 'layout_excluir',
        'importacao_registrar', 'importacoes_listar', 'importacao_arquivo', 'importacao_excluir',
        'log_registrar', 'logs_listar', 'logs_resumo', 'logs_retencao', 'logs_retencao_definir',
        'logs_limpar', 'estagios_listar', 'estagio_criar', 'estagio_atualizar', 'estagio_excluir',
        'locais_listar', 'local_criar', 'local_atualizar', 'local_excluir',
        'locais_dos_pedidos', 'locais_por_grupo', 'locais_definir', 'locais_definir_lote',
        'locais_pecas_listar'
    ];
    r record;
begin
    for r in
        select p.oid::regprocedure as assinatura
          from pg_proc p
          join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'public'
           and p.proname = any (v_api)
    loop
        execute format('grant execute on function %s to anon, authenticated', r.assinatura);
    end loop;
end;
$abrir$;


-- -----------------------------------------------------------------------------
-- D) EMPRESA NOVA JA NASCE COM OS ESTAGIOS (1=CONFERENCIA, 2=SAIDA, 3=ENTREGA)
-- -----------------------------------------------------------------------------
create or replace function public.empresa_semear_estagios()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    insert into public.estagio (empresa_id, numero, nome, cor)
    values (new.id, 1, 'CONFERENCIA', '#90ee90'),
           (new.id, 2, 'SAIDA',       '#f08080'),
           (new.id, 3, 'ENTREGA',     '#0000ff')
    on conflict (empresa_id, numero) do nothing;
    return new;
end;
$$;

drop trigger if exists tg_empresa_estagios on public.empresa;
create trigger tg_empresa_estagios
    after insert on public.empresa
    for each row execute function public.empresa_semear_estagios();

/* empresas que ficaram sem estagio (criadas depois da 00111) */
insert into public.estagio (empresa_id, numero, nome, cor)
select e.id, x.numero, x.nome, x.cor
  from public.empresa e
  cross join (values
        (1, 'CONFERENCIA', '#90ee90'),
        (2, 'SAIDA',       '#f08080'),
        (3, 'ENTREGA',     '#0000ff')
    ) as x(numero, nome, cor)
 where not exists (select 1 from public.estagio s where s.empresa_id = e.id)
on conflict (empresa_id, numero) do nothing;


-- -----------------------------------------------------------------------------
-- E) DESFAZ A POLUICAO DO TESTE DE AUDITORIA (empresa 1 = novomundo)
--    14 fabricas criadas por criar_fabricas_padrao(1) + 1 linha de log.
--    A lista de controles e a mesma que aparece na tela Fábricas; todas estao
--    sem pedido nenhum. Os mapas de layout gravados por `aplicar_layout_catalogo`
--    no mesmo dia tambem saem (o cliente volta ao que tinha antes).
-- -----------------------------------------------------------------------------
delete from public.layout_mapa
 where empresa_id = 1
   and criado_em >= timestamp '2026-09-23 00:00:00';

delete from public.layout l
 where l.empresa_id = 1
   and l.controle in (50, 57, 58, 60, 61, 64, 66, 67, 68, 69, 70, 77, 78, 79)
   and not exists (select 1 from public.pedido p where p.idlayout = l.controle);

delete from public.log_conferencia lc
 where lc.empresa_id = 1
   and lc.usuario_login = 'x'
   and lc.valor_lido = 'x';

notify pgrst, 'reload schema';


-- -----------------------------------------------------------------------------
-- VERIFICACAO (rodar depois de aplicar)
-- -----------------------------------------------------------------------------
-- -- 1) nenhuma funcao interna aberta para anon (a lista tem que ser so a da API):
-- select p.proname
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--  where n.nspname = 'public'
--    and has_function_privilege('anon', p.oid, 'EXECUTE')
--  order by 1;
--
-- -- 2) sessao x usuario divergentes (tem que vir vazio):
-- select s.token, u.login, e1.slug as empresa_da_sessao, e2.slug as empresa_do_usuario
--   from public.sessao s
--   join public.usuario u on u.id = s.usuario_id
--   join public.empresa e1 on e1.id = s.empresa_id
--   left join public.empresa e2 on e2.id = u.empresa_id
--  where u.empresa_id is distinct from s.empresa_id;
--
-- -- 3) empresa sem estagio (tem que vir vazio):
-- select e.id, e.slug from public.empresa e
--  where not exists (select 1 from public.estagio s where s.empresa_id = e.id);
--
-- -- 4) novomundo de volta com 17 fabricas:
-- select count(*) from public.layout where empresa_id = 1;
