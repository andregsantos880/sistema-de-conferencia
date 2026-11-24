using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

namespace Persistencia
{
    /// <summary>
    /// Conexao com o banco da instalacao (SQL Server).
    ///
    /// As credenciais vem da tela de login: FormLogin.SetaBanco() grava
    /// servidor/banco/usuario/senha em Persistencia.Properties.Settings e a
    /// connection string e montada a partir delas a cada chamada.
    /// </summary>
    public static class Conexao
    {
        private static SqlConnection instancia;
        private static string connectionStringAtual;

        public static SqlConnection RetornaConexao(string conexao = null)
        {
            string atual = MontarConnectionString();

            // o login pode trocar o banco (GVS/ADMIN/RAFAEL): recria so quando muda
            if (instancia == null || !string.Equals(atual, connectionStringAtual, StringComparison.Ordinal))
            {
                if (instancia != null)
                    instancia.Dispose();

                instancia = new SqlConnection(atual);
                connectionStringAtual = atual;
            }

            if (instancia.State != ConnectionState.Open)
                instancia.Open();

            return instancia;
        }

        private static string MontarConnectionString()
        {
            var config = Properties.Settings.Default;

            return string.Format(
                "Data Source={0};Initial Catalog={1};Persist Security Info=True;User ID={2};Password={3}",
                config.servidor, config.banco, config.usuario, config.senha);
        }
    }

    /// <summary>
    /// Insercao em lote via SqlBulkCopy. Cada propriedade do DTO vira a coluna
    /// de mesmo nome, entao o DTO nao precisa listar ID/colunas opcionais.
    /// </summary>
    public static class ConexaoBulk
    {
        public static void InserirBulk<T>(this IDbConnection conexao, List<T> lista, string tabela = "PEDIDO")
        {
            if (conexao == null || lista == null || lista.Count == 0)
                return;

            var propriedades = typeof(T).GetProperties()
                .Where(p => p.CanRead)
                .ToArray();

            var dados = new DataTable(tabela);
            foreach (var propriedade in propriedades)
            {
                Type tipo = Nullable.GetUnderlyingType(propriedade.PropertyType) ?? propriedade.PropertyType;
                dados.Columns.Add(propriedade.Name, tipo);
            }

            foreach (var item in lista)
            {
                var linha = dados.NewRow();
                foreach (var propriedade in propriedades)
                    linha[propriedade.Name] = propriedade.GetValue(item, null) ?? DBNull.Value;
                dados.Rows.Add(linha);
            }

            var sqlConnection = conexao as SqlConnection ?? new SqlConnection(conexao.ConnectionString);
            bool abrir = sqlConnection.State != ConnectionState.Open;

            if (abrir)
                sqlConnection.Open();

            try
            {
                using (var bulk = new SqlBulkCopy(sqlConnection))
                {
                    bulk.DestinationTableName = tabela;
                    bulk.BulkCopyTimeout = 300;

                    foreach (var propriedade in propriedades)
                        bulk.ColumnMappings.Add(propriedade.Name, propriedade.Name);

                    bulk.WriteToServer(dados);
                }
            }
            finally
            {
                if (abrir)
                    sqlConnection.Close();
            }
        }
    }
}
