"""Testes da aba Opções (admin): tipos normativos, categorias de fornecimento
e upload de vários arquivos na mesma normativa."""
import http.client
import json
import os
import sys
import tempfile
import threading
import unittest
from datetime import datetime, timedelta
from http.server import HTTPServer

BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if BASE_DIR not in sys.path:
    sys.path.insert(0, BASE_DIR)

import app.database as dbmod
from app.database import init_db, get_db_connection, hash_password, DEFAULT_SUPPLY_CATEGORIES
from app.auth import SESSIONS
from app.server import HSAHandler, UPLOADS_DIR, _LOGIN_FAILURES

PDF_BYTES = b"%PDF-1.7\nconteudo de teste\n%%EOF"


class TestOpcoesAdmin(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self._db_backup = dbmod.DB_PATH
        dbmod.DB_PATH = os.path.join(self._tmp.name, "opcoes_test.db")
        init_db()
        _LOGIN_FAILURES.clear()
        self._srv = HTTPServer(("127.0.0.1", 0), HSAHandler)
        self._port = self._srv.server_address[1]
        threading.Thread(target=self._srv.serve_forever, daemon=True).start()
        self._uploaded_paths = []

    def tearDown(self):
        # Remove fisicamente os arquivos de upload gerados pelo teste
        conn = get_db_connection()
        try:
            paths = [r["file_path"] for r in conn.execute("SELECT file_path FROM documents").fetchall()]
        except Exception:
            paths = []
        conn.close()
        for nome in paths + self._uploaded_paths:
            caminho = os.path.join(UPLOADS_DIR, os.path.basename(nome))
            if os.path.isfile(caminho):
                os.remove(caminho)
        self._srv.shutdown()
        self._srv.server_close()
        dbmod.DB_PATH = self._db_backup
        SESSIONS.clear()
        _LOGIN_FAILURES.clear()
        self._tmp.cleanup()

    # ---------- helpers ----------
    def _req(self, method, path, body=None, cookie=None):
        headers = {"Content-Type": "application/json"}
        if cookie:
            headers["Cookie"] = cookie
        conn = http.client.HTTPConnection("127.0.0.1", self._port, timeout=15)
        try:
            payload = json.dumps(body).encode() if body is not None else None
            conn.request(method, path, body=payload, headers=headers)
            resp = conn.getresponse()
            data = resp.read()
            return resp.status, resp.headers, data
        finally:
            conn.close()

    def _login(self, email="admin", password="admin123"):
        status, headers, data = self._req("POST", "/api/auth/login",
                                          {"email": email, "password": password})
        self.assertEqual(status, 200, data.decode())
        cookie = headers.get("Set-Cookie", "").split(";")[0]
        self.assertIn("hsa_session=", cookie)
        return cookie

    def _insert_supplier(self, categoria, cnpj="11.111.111/0001-11"):
        conn = get_db_connection()
        cur = conn.cursor()
        now = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        cur.execute("""
            INSERT INTO suppliers (razao_social, cnpj, email, categoria, status, created_at, updated_at)
            VALUES ('Fornecedor Teste HSA', ?, 'teste@hsa.test', ?, 'regular', ?, ?)
        """, (cnpj, categoria, now, now))
        supp_id = cur.lastrowid
        conn.commit()
        conn.close()
        return supp_id

    def _upload(self, cookie, supplier_id, doc_type_code, files, title="Documento Teste HSA", file_dates=None, include_global_dates=True):
        boundary = "----HSATestBoundary9876"
        partes = []

        def campo(nome, valor):
            partes.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{nome}\"\r\n\r\n{valor}\r\n".encode())

        hoje = datetime.now().date()
        campo("supplier_id", str(supplier_id))
        campo("doc_type_code", doc_type_code)
        campo("title", title)
        if include_global_dates:
            campo("data_emissao", hoje.isoformat())
            campo("data_vencimento", (hoje + timedelta(days=365)).isoformat())
        if file_dates is not None:
            campo("file_dates", json.dumps(file_dates))
        for filename, conteudo, mime in files:
            partes.append(
                f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{filename}\"\r\n"
                f"Content-Type: {mime}\r\n\r\n".encode() + conteudo + b"\r\n")
        partes.append(f"--{boundary}--\r\n".encode())
        body = b"".join(partes)

        conn = http.client.HTTPConnection("127.0.0.1", self._port, timeout=15)
        try:
            conn.request("POST", "/api/documents/upload", body=body,
                         headers={"Content-Type": f"multipart/form-data; boundary={boundary}",
                                  "Cookie": cookie})
            resp = conn.getresponse()
            data = resp.read()
            return resp.status, json.loads(data.decode() or "{}")
        finally:
            conn.close()

    # ---------- categorias ----------
    def test_categorias_seed_crud_e_propagacao_renomeacao(self):
        admin = self._login()
        status, _, data = self._req("GET", "/api/supply-categories", cookie=admin)
        self.assertEqual(status, 200)
        cats = json.loads(data.decode())
        nomes = [c["name"] for c in cats]
        for padrao in DEFAULT_SUPPLY_CATEGORIES:
            self.assertIn(padrao, nomes)

        status, _, data = self._req("POST", "/api/supply-categories",
                                    {"name": "Categoria Teste HSA"}, cookie=admin)
        self.assertEqual(status, 200, data.decode())
        cat_id = json.loads(data.decode())["id"]

        status, _, _ = self._req("POST", "/api/supply-categories",
                                 {"name": "categoria teste hsa"}, cookie=admin)
        self.assertEqual(status, 400)  # duplicada (case-insensitive)

        # Fornecedor usando a categoria
        supp_id = self._insert_supplier("Categoria Teste HSA, Gases Medicinais")

        # Renomear propaga para o fornecedor
        status, _, data = self._req("PUT", f"/api/supply-categories/{cat_id}",
                                    {"name": "Categoria Renomeada HSA"}, cookie=admin)
        self.assertEqual(status, 200, data.decode())
        conn = get_db_connection()
        cat_supp = conn.execute("SELECT categoria FROM suppliers WHERE id = ?", (supp_id,)).fetchone()["categoria"]
        conn.close()
        self.assertEqual(cat_supp, "Categoria Renomeada HSA, Gases Medicinais")

        # Excluir categoria em uso é bloqueado
        status, _, _ = self._req("DELETE", f"/api/supply-categories/{cat_id}", cookie=admin)
        self.assertEqual(status, 409)

        # Sem uso, exclui
        conn = get_db_connection()
        conn.execute("UPDATE suppliers SET categoria = 'Gases Medicinais' WHERE id = ?", (supp_id,))
        conn.commit()
        conn.close()
        status, _, data = self._req("DELETE", f"/api/supply-categories/{cat_id}", cookie=admin)
        self.assertEqual(status, 200, data.decode())

    # ---------- tipos normativos + upload múltiplo ----------
    def test_tipos_normativos_crud_e_upload_multiplo_mesma_normativa(self):
        admin = self._login()
        status, _, data = self._req("POST", "/api/document-types",
                                    {"name": "Tipo Teste Normativo HSA", "is_mandatory": False,
                                     "default_validity_days": 90},
                                    cookie=admin)
        self.assertEqual(status, 200, data.decode())
        criado = json.loads(data.decode())
        tipo_id, codigo = criado["id"], criado["code"]
        self.assertEqual(codigo, "TIPO_TESTE_NORMATIVO_HSA")

        # Tipos normativos não têm mais categoria alvo
        status, _, data = self._req("GET", "/api/document-types", cookie=admin)
        self.assertEqual(status, 200)
        tipo_listado = [t for t in json.loads(data.decode()) if t["id"] == tipo_id][0]
        self.assertNotIn("target_category", tipo_listado)

        # Editar a nomenclatura escrita
        status, _, data = self._req("PUT", f"/api/document-types/{tipo_id}",
                                    {"name": "Tipo Teste Normativo Renomeado"}, cookie=admin)
        self.assertEqual(status, 200, data.decode())
        conn = get_db_connection()
        self.assertEqual(conn.execute("SELECT name FROM document_types WHERE id = ?",
                                      (tipo_id,)).fetchone()["name"],
                         "Tipo Teste Normativo Renomeado")
        conn.close()

        # Vários arquivos na mesma normativa (mesmo tipo/título/prazos)
        supp_id = self._insert_supplier("Gases Medicinais", cnpj="22.222.222/0001-22")
        status, resp = self._upload(admin, supp_id, codigo, [
            ("pagina1.pdf", PDF_BYTES, "application/pdf"),
            ("pagina2.pdf", PDF_BYTES + b"2", "application/pdf"),
        ])
        self.assertEqual(status, 200, resp)
        self.assertEqual(resp["count"], 2)
        self.assertEqual(len(resp["document_ids"]), 2)
        self.assertEqual(resp["filenames"], ["pagina1.pdf", "pagina2.pdf"])

        conn = get_db_connection()
        docs = conn.execute("SELECT doc_type_code, title, file_path FROM documents WHERE supplier_id = ?",
                            (supp_id,)).fetchall()
        self.assertEqual(len(docs), 2)
        self.assertTrue(all(d["doc_type_code"] == codigo for d in docs))
        self.assertEqual(len({d["file_path"] for d in docs}), 2)  # arquivos distintos
        conn.close()

        # Excluir tipo com documentos é bloqueado (409)
        status, _, _ = self._req("DELETE", f"/api/document-types/{tipo_id}", cookie=admin)
        self.assertEqual(status, 409)

        # Trocar o código atualiza os documentos vinculados
        status, _, data = self._req("PUT", f"/api/document-types/{tipo_id}",
                                    {"code": "TIPO_TESTE_CODIGO_NOVO"}, cookie=admin)
        self.assertEqual(status, 200, data.decode())
        conn = get_db_connection()
        codigos = [r["doc_type_code"] for r in
                   conn.execute("SELECT doc_type_code FROM documents WHERE supplier_id = ?", (supp_id,)).fetchall()]
        conn.close()
        self.assertEqual(codigos, ["TIPO_TESTE_CODIGO_NOVO"] * 2)

        # Sem documentos, a exclusão funciona
        status, _, _ = self._req("DELETE", f"/api/documents/{resp['document_ids'][0]}", cookie=admin)
        self.assertEqual(status, 200)
        status, _, _ = self._req("DELETE", f"/api/documents/{resp['document_ids'][1]}", cookie=admin)
        self.assertEqual(status, 200)
        status, _, data = self._req("DELETE", f"/api/document-types/{tipo_id}", cookie=admin)
        self.assertEqual(status, 200, data.decode())

    def test_upload_lote_com_arquivo_invalido_nao_grava_nada(self):
        admin = self._login()
        supp_id = self._insert_supplier("Gases Medicinais", cnpj="33.333.333/0001-33")
        conn = get_db_connection()
        tipo = conn.execute("SELECT code FROM document_types ORDER BY id LIMIT 1").fetchone()
        conn.close()
        status, resp = self._upload(admin, supp_id, tipo["code"], [
            ("ok.pdf", PDF_BYTES, "application/pdf"),
            ("falso.pdf", b"<html>nao e pdf</html>", "application/pdf"),
        ])
        self.assertEqual(status, 400)
        self.assertFalse(resp.get("success"))
        conn = get_db_connection()
        total = conn.execute("SELECT COUNT(*) AS n FROM documents WHERE supplier_id = ?",
                             (supp_id,)).fetchone()["n"]
        conn.close()
        self.assertEqual(total, 0)

    def test_upload_multiplo_com_datas_diferentes_por_arquivo(self):
        admin = self._login()
        supp_id = self._insert_supplier("Gases Medicinais", cnpj="44.444.444/0001-44")
        conn = get_db_connection()
        tipo = conn.execute("SELECT code FROM document_types ORDER BY id LIMIT 1").fetchone()
        conn.close()

        datas = [
            {"data_emissao": "2026-01-10", "data_vencimento": "2027-01-10"},
            {"data_emissao": "2026-06-15", "data_vencimento": "2027-06-15"},
        ]
        status, resp = self._upload(
            admin, supp_id, tipo["code"],
            [
                ("doc_a.pdf", PDF_BYTES + b"A", "application/pdf"),
                ("doc_b.pdf", PDF_BYTES + b"B", "application/pdf"),
            ],
            file_dates=datas,
            include_global_dates=False,
        )
        self.assertEqual(status, 200, resp)
        self.assertEqual(resp["count"], 2)
        self.assertEqual(len(resp["items"]), 2)
        self.assertEqual(resp["items"][0]["data_emissao"], "2026-01-10")
        self.assertEqual(resp["items"][0]["data_vencimento"], "2027-01-10")
        self.assertEqual(resp["items"][1]["data_emissao"], "2026-06-15")
        self.assertEqual(resp["items"][1]["data_vencimento"], "2027-06-15")

        conn = get_db_connection()
        rows = conn.execute(
            "SELECT file_name, data_emissao, data_vencimento FROM documents WHERE supplier_id = ? ORDER BY id",
            (supp_id,)
        ).fetchall()
        conn.close()
        self.assertEqual([(r["file_name"], r["data_emissao"], r["data_vencimento"]) for r in rows], [
            ("doc_a.pdf", "2026-01-10", "2027-01-10"),
            ("doc_b.pdf", "2026-06-15", "2027-06-15"),
        ])

    def test_upload_multiplo_file_dates_invalido_nao_grava_nada(self):
        admin = self._login()
        supp_id = self._insert_supplier("Gases Medicinais", cnpj="55.555.555/0001-55")
        conn = get_db_connection()
        tipo = conn.execute("SELECT code FROM document_types ORDER BY id LIMIT 1").fetchone()
        conn.close()

        # Quantidade divergente de file_dates vs arquivos
        status, resp = self._upload(
            admin, supp_id, tipo["code"],
            [
                ("doc1.pdf", PDF_BYTES + b"1", "application/pdf"),
                ("doc2.pdf", PDF_BYTES + b"2", "application/pdf"),
            ],
            file_dates=[{"data_emissao": "2026-01-10", "data_vencimento": "2027-01-10"}],
            include_global_dates=False,
        )
        self.assertEqual(status, 400)
        self.assertFalse(resp.get("success"))

        conn = get_db_connection()
        total = conn.execute("SELECT COUNT(*) AS n FROM documents WHERE supplier_id = ?",
                             (supp_id,)).fetchone()["n"]
        conn.close()
        self.assertEqual(total, 0)

    # ---------- permissões ----------
    def test_gestao_opcoes_exige_admin(self):
        conn = get_db_connection()
        cur = conn.cursor()
        cur.execute("""
            INSERT INTO users (name, email, password_hash, role, supplier_id, active, created_at)
            VALUES ('Compras Teste', 'compras.opcoes@hsa.test', ?, 'compras', NULL, 1, '2026-01-01 00:00:00')
        """, (hash_password("compras123"),))
        compras_id = cur.lastrowid
        conn.commit()
        conn.close()

        compras = self._login("compras.opcoes@hsa.test", "compras123")
        # Listagens são permitidas; mutações da aba Opções, não
        status, _, _ = self._req("GET", "/api/supply-categories", cookie=compras)
        self.assertEqual(status, 200)
        status, _, _ = self._req("POST", "/api/supply-categories",
                                 {"name": "Categoria Indevida"}, cookie=compras)
        self.assertEqual(status, 403)
        status, _, _ = self._req("POST", "/api/document-types",
                                 {"name": "Tipo Indevido"}, cookie=compras)
        self.assertEqual(status, 403)
        status, _, _ = self._req("PUT", "/api/document-types/1", {"name": "X"}, cookie=compras)
        self.assertEqual(status, 403)
        status, _, _ = self._req("DELETE", "/api/supply-categories/1", cookie=compras)
        self.assertEqual(status, 403)
        status, _, _ = self._req("DELETE", "/api/document-types/1", cookie=compras)
        self.assertEqual(status, 403)

        # Sem login: 401/403
        status, _, _ = self._req("POST", "/api/supply-categories", {"name": "Categoria Indevida"})
        self.assertIn(status, (401, 403))


if __name__ == "__main__":
    unittest.main()
