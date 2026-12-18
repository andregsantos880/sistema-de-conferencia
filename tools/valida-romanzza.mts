import { readFileSync } from 'node:fs';
import { analisarArquivo, comoLayoutFabrica } from '../web/src/lib/parsers.ts';
import type { LayoutSalvo } from '../web/src/lib/api.ts';

const layout: LayoutSalvo = {
  tipo: 'delimitado',
  delimitador: ';',
  linha_inicial: 1,
  tem_cabecalho: true,
  linha_minima: 0,
  registro: null,
  campos: { pecliente: 0, ordcompra: 1, descricao1: 3, etiqueta: 4, cliente: 7, produto: 11 },
  fixos: { qtde: 1, volume: 1 },
  derivados: {},
};

const arquivos = [
  'C:/GIT/Sysconf/Layouts/Romanzza/ROMANZZA_CARGA22322_202612170837.txt',
  'C:/GIT/Sysconf/Layouts/Romanzza/ROMANZZA_CARGA22408_202612170836.txt',
  'C:/GIT/Sysconf/Layouts/Romanzza/ROMANZZA_CARGA22408_202612170837.txt',
];

for (const caminho of arquivos) {
  const conteudo = readFileSync(caminho, 'utf8');
  const r = analisarArquivo(conteudo, { idlayout: 26, nomeArquivo: caminho.split('/').pop()!, fabrica: 'Romanzza', layout: comoLayoutFabrica(layout) });
  const ocs = [...new Set(r.linhas.map((l) => l.ordcompra))];
  const etiqs = new Set(r.linhas.map((l) => l.etiqueta));
  const alvo = r.linhas.find((l) => l.etiqueta === '0071013571');
  console.log('===', caminho.split('/').pop());
  console.log('  origem:', r.origem, '| linhas:', r.linhas.length, '| descartadas:', r.descartadas, '| OCs:', ocs.length, '| etiquetas únicas:', etiqs.size);
  if (alvo) {
    console.log('  0071013571 =>', JSON.stringify({ oc: alvo.ordcompra, cli: alvo.cliente, pe: alvo.pecliente, prod: alvo.produto, desc: alvo.descricao1, qtde: alvo.qtde, vol: alvo.volume }));
  }
}
