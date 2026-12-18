#!/usr/bin/env node
/*
 * Servidor MCP do SysConf (stdio, sem dependencias).
 *
 * Uso 1 - MCP (VS Code / Copilot / Power Automate):
 *   node tools/sysconf-mcp.js
 *   -> JSON-RPC 2.0 por stdin/stdout (initialize, tools/list, tools/call).
 *
 * Uso 2 - linha de comando (usado pelo Power Automate, acao "Executar aplicativo"):
 *   node tools/sysconf-mcp.js --call sysconf_resumo "{\"fabrica\":50}"
 *   -> imprime o resultado em texto (codigo de saida 1 em erro).
 *
 * A conexao vem das configuracoes gravadas pela tela de login do desktop
 * (Persistencia.Properties.Settings no user.config). Pode ser sobrescrita por
 * SYSCONF_DB_SERVIDOR / SYSCONF_DB_BANCO / SYSCONF_DB_USUARIO / SYSCONF_DB_SENHA.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const readline = require('readline');
const { spawnSync } = require('child_process');

/* ------------------------------------------------------------------ conexao */

function lerUserConfig() {
  const base = path.join(process.env.LOCALAPPDATA || '', 'Softwerd');
  if (!fs.existsSync(base)) return null;

  const pastas = fs.readdirSync(base).filter((nome) => nome.startsWith('App.exe_Url_'));
  for (const pasta of pastas) {
    const raiz = path.join(base, pasta);
    const versoes = fs.existsSync(raiz) ? fs.readdirSync(raiz) : [];
    for (const versao of versoes) {
      const arquivo = path.join(raiz, versao, 'user.config');
      if (!fs.existsSync(arquivo)) continue;
      try {
        return fs.readFileSync(arquivo, 'utf8');
      } catch {
        /* tenta a proxima */
      }
    }
  }
  return null;
}

/** Extrai uma secao do user.config (ex.: Persistencia.Properties.Settings). */
function secao(xml, nome) {
  const padrao = new RegExp(`<${nome}>[\\s\\S]*?</${nome}>`, 'i');
  const achado = padrao.exec(xml || '');
  return achado ? achado[0] : '';
}

/** Le uma setting dentro de uma secao (o login usa nome/senha iguais aos do banco). */
function setting(texto, nome) {
  const padrao = new RegExp(`<setting name="${nome}"[^>]*>\\s*<value>([^<]*)</value>`, 'i');
  const achado = padrao.exec(texto || '');
  return achado ? achado[1].trim() : '';
}

function conexao() {
  const xml = secao(lerUserConfig(), 'Persistencia.Properties.Settings');
  const env = process.env;

  const cfg = {
    servidor: env.SYSCONF_DB_SERVIDOR || setting(xml, 'servidor'),
    banco: env.SYSCONF_DB_BANCO || setting(xml, 'banco'),
    usuario: env.SYSCONF_DB_USUARIO || setting(xml, 'usuario'),
    senha: env.SYSCONF_DB_SENHA || setting(xml, 'senha')
  };

  const faltando = Object.entries(cfg)
    .filter(([, valor]) => !valor)
    .map(([chave]) => chave);

  if (faltando.length) {
    throw new Error(
      'Conexao nao configurada (faltando: ' +
        faltando.join(', ') +
        '). Abra o SysConf desktop e faca login, ou defina SYSCONF_DB_*.'
    );
  }
  return cfg;
}

/* ---------------------------------------------------------------- sql server */

function consultar(sql) {
  const cfg = conexao();
  const argumentos = [
    '-S', cfg.servidor,
    '-d', cfg.banco,
    '-U', cfg.usuario,
    '-P', cfg.senha,
    '-l', '30',
    '-Q', 'SET NOCOUNT ON;' + sql,
    '-h', '-1',   // sem cabecalho
    '-W',         // sem espacos a direita
    '-s', '|',    // separador de colunas
    '-r', '1'     // saida simples (sem rodape)
  ];

  const resultado = spawnSync('sqlcmd', argumentos, { encoding: 'utf8', timeout: 60000, windowsHide: true });
  if (resultado.error) throw new Error('Falha ao executar sqlcmd: ' + resultado.error.message);

  const saida = (resultado.stdout || '').replace(/\r/g, '');
  const erro = (resultado.stderr || '').trim();
  if (resultado.status !== 0 || (erro && !saida)) {
    throw new Error(erro || saida.trim() || 'sqlcmd falhou com codigo ' + resultado.status);
  }

  return saida
    .split('\n')
    .map((linha) => linha.trimEnd())
    .filter((linha) => linha.length > 0)
    .map((linha) => linha.split('|').map((valor) => valor.trim()));
}

function inteiro(valor, nome, padrao) {
  if (valor === undefined || valor === null || valor === '') {
    if (padrao === undefined) throw new Error('Informe ' + nome + '.');
    return padrao;
  }
  const numero = Number(valor);
  if (!Number.isInteger(numero) || numero < 0 || numero > 1000000) {
    throw new Error(nome + ' deve ser um numero inteiro valido.');
  }
  return numero;
}

function texto(valor, nome, maximo = 60) {
  if (typeof valor !== 'string' || valor.trim() === '') throw new Error('Informe ' + nome + '.');
  const limpo = valor.trim();
  if (limpo.length > maximo) throw new Error(nome + ' deve ter no maximo ' + maximo + ' caracteres.');
  if (!/^[0-9A-Za-zÀ-ÿ ._\/-]+$/.test(limpo)) throw new Error(nome + ' contem caracteres invalidos.');
  return limpo;
}

/* --------------------------------------------------------------------- tools */

const FERRAMENTAS = [
  {
    name: 'sysconf_fabricas',
    description: 'Lista as fabricas ativas cadastradas no SysConf (controle e nome).',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
    run: () => {
      const linhas = consultar('SELECT CONTROLE, NOME FROM LAYOUT WHERE FlAtivo = 1 ORDER BY NOME;');
      if (!linhas.length) return 'Nenhuma fabrica ativa.';
      return linhas.map(([controle, nome]) => `${controle} - ${nome}`).join('\n');
    }
  },
  {
    name: 'sysconf_resumo',
    description: 'Resume os pedidos de uma fabrica por status (0=normal, 1=conferido, 2=saida, 3=entrega).',
    inputSchema: {
      type: 'object',
      properties: { fabrica: { type: 'integer', description: 'Controle da fabrica (LAYOUT.CONTROLE). Omitido = todas.' } },
      additionalProperties: false
    },
    run: (args) => {
      const fabrica = inteiro(args.fabrica, 'fabrica', null);
      const filtro = fabrica === null ? '' : ` WHERE IdLayout = ${fabrica}`;
      const linhas = consultar(`SELECT STATUS, COUNT(*), SUM(QTDE) FROM PEDIDO${filtro} GROUP BY STATUS ORDER BY STATUS;`);
      if (!linhas.length) return 'Nenhum pedido.';
      const total = linhas.reduce((soma, linha) => soma + Number(linha[1]), 0);
      const corpo = linhas.map(([status, qtd, soma]) => `status ${status}: ${qtd} pecas (qtde ${soma})`).join('\n');
      return `${fabrica === null ? 'Todas as fabricas' : 'Fabrica ' + fabrica} - ${total} pecas\n${corpo}`;
    }
  },
  {
    name: 'sysconf_buscar',
    description: 'Busca uma peca pela etiqueta e devolve fabrica, descricao, quantidade e status.',
    inputSchema: {
      type: 'object',
      properties: { etiqueta: { type: 'string', description: 'Codigo de barras da peca (ETIQUETA).' } },
      required: ['etiqueta'],
      additionalProperties: false
    },
    run: (args) => {
      const etiqueta = texto(args.etiqueta, 'etiqueta', 50).replace(/'/g, "''");
      const linhas = consultar(
        `SELECT TOP 5 p.ETIQUETA, p.IdLayout, l.NOME, p.PECLIENTE, p.DESCRICAO1, p.QTDE, p.STATUS, p.VOLUME, p.SEQUENCIA
           FROM PEDIDO p LEFT JOIN LAYOUT l ON l.CONTROLE = p.IdLayout
          WHERE p.ETIQUETA = '${etiqueta}' ORDER BY p.ID DESC;`
      );
      if (!linhas.length) return `Etiqueta ${etiqueta} nao encontrada.`;
      return linhas
        .map(
          ([etq, layout, fabrica, pedido, descricao, qtde, status, volume, sequencia]) =>
            `etiqueta ${etq} | fabrica ${fabrica || layout} | pedido ${pedido} | qtde ${qtde} | ` +
            `status ${status} | vol ${volume} | seq ${sequencia} | ${descricao}`
        )
        .join('\n');
    }
  },
  {
    name: 'sysconf_ultima_importacao',
    description: 'Mostra a ultima carga importada (nome do arquivo, pecas e data) de uma fabrica.',
    inputSchema: {
      type: 'object',
      properties: { fabrica: { type: 'integer', description: 'Controle da fabrica.' } },
      required: ['fabrica'],
      additionalProperties: false
    },
    run: (args) => {
      const fabrica = inteiro(args.fabrica, 'fabrica');
      const linhas = consultar(
        `SELECT TOP 1 ARQUIVO, COUNT(*), MIN(DATAINC), MAX(DATAINC)
           FROM PEDIDO WHERE IdLayout = ${fabrica}
          GROUP BY ARQUIVO ORDER BY MAX(DATAINC) DESC;`
      );
      if (!linhas.length) return `Fabrica ${fabrica} nao tem pedidos importados.`;
      const [arquivo, pecas, inicio, fim] = linhas[0];
      return `${arquivo}\npecas: ${pecas}\ncriado: ${inicio}\nultima data: ${fim}`;
    }
  }
];

function executarFerramenta(nome, args) {
  const ferramenta = FERRAMENTAS.find((item) => item.name === nome);
  if (!ferramenta) throw new Error('Ferramenta desconhecida: ' + nome);
  return String(ferramenta.run(args && typeof args === 'object' ? args : {}));
}

/* --------------------------------------------------------------- MCP stdio  */

function responder(id, resultado) {
  process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, result: resultado }) + '\n');
}

function responderErro(id, mensagem) {
  process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, error: { code: -32000, message: mensagem } }) + '\n');
}

function tratarMensagem(mensagem) {
  const id = mensagem.id;
  const metodo = mensagem.method;

  if (metodo === 'initialize') {
    responder(id, {
      protocolVersion: '2024-11-05',
      capabilities: { tools: {} },
      serverInfo: { name: 'sysconf', version: '1.0.0' }
    });
    return;
  }

  if (metodo === 'tools/list') {
    responder(id, {
      tools: FERRAMENTAS.map((item) => ({ name: item.name, description: item.description, inputSchema: item.inputSchema }))
    });
    return;
  }

  if (metodo === 'tools/call') {
    try {
      const saida = executarFerramenta(mensagem.params?.name, mensagem.params?.arguments);
      responder(id, { content: [{ type: 'text', text: saida }] });
    } catch (falha) {
      responder(id, { content: [{ type: 'text', text: falha.message }], isError: true });
    }
    return;
  }

  if (metodo === 'ping') {
    responder(id, {});
    return;
  }

  /* notificacoes (sem id) nao recebem resposta */
  if (id === undefined || id === null) return;
  responderErro(id, 'Metodo nao suportado: ' + metodo);
}

function modoCli(argv) {
  const indice = argv.indexOf('--call');
  const nome = argv[indice + 1];
  const json = argv[indice + 2] || '{}';

  try {
    const args = JSON.parse(json);
    process.stdout.write(executarFerramenta(nome, args) + '\n');
  } catch (falha) {
    process.stderr.write(falha.message + '\n');
    process.exit(1);
  }
}

function principal() {
  const argv = process.argv.slice(2);

  if (argv.includes('--help')) {
    process.stdout.write(
      'Uso:\n' +
        '  node tools/sysconf-mcp.js                      (servidor MCP por stdio)\n' +
        '  node tools/sysconf-mcp.js --call <tool> <json> (uma chamada e sai)\n' +
        '  node tools/sysconf-mcp.js --list               (lista as ferramentas)\n'
    );
    return;
  }

  if (argv.includes('--list')) {
    FERRAMENTAS.forEach((item) => process.stdout.write(`${item.name}: ${item.description}\n`));
    return;
  }

  if (argv.includes('--call')) {
    modoCli(argv);
    return;
  }

  const entrada = readline.createInterface({ input: process.stdin, terminal: false });
  entrada.on('line', (linha) => {
    const texto = linha.trim();
    if (!texto) return;
    let mensagem;
    try {
      mensagem = JSON.parse(texto);
    } catch {
      process.stdout.write(
        JSON.stringify({ jsonrpc: '2.0', id: null, error: { code: -32700, message: 'JSON invalido' } }) + '\n'
      );
      return;
    }
    tratarMensagem(mensagem);
  });
}

if (require.main === module) principal();

module.exports = { FERRAMENTAS, executarFerramenta };
