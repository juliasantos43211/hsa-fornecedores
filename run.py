"""
Main entry point for Hospital Santo Antônio - Sistema de Gestão de Fornecedores
Launches the background CRON daemon and the HTTP Server.
"""
import sys
import os
import socket
import threading
import time
from http.server import ThreadingHTTPServer

# Ensure project root is in sys.path
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
if BASE_DIR not in sys.path:
    sys.path.insert(0, BASE_DIR)

from app.database import init_db
from app.cron import CronDaemon
from app.server import HSAHandler

def run_server(port: int):
    try:
        server_address = ('0.0.0.0', port)
        httpd = ThreadingHTTPServer(server_address, HSAHandler)
        print(f"  -> Servidor Web ativo e operando em: http://localhost:{port}")
        httpd.serve_forever()
    except OSError as e:
        print(f"  -> Porta {port} indisponível ({e}).")

def main():
    print("=" * 70)
    print(" HOSPITAL SANTO ANTÔNIO - A NOSSA SANTA CASA (CURVELO/MG)")
    print(" Plataforma Web de Qualificação e Gestão de Fornecedores")
    print(" Referência: Ofício Nº 045/2026/TI/HSA")
    print("=" * 70)

    # 1. Initialize DB and Seed Data
    print("[1/3] Verificando e inicializando banco de dados SQLite...")
    init_db()

    # 2. Start Automated CRON Daemon
    print("[2/3] Iniciando Motor de Notificações e Monitoramento de Prazos (CRON)...")
    cron_daemon = CronDaemon(interval_seconds=86400) # Runs daily
    cron_daemon.start()

    # 3. Start Web Server on port 8800
    print("[3/3] Iniciando Servidor Web:")
    t_8800 = threading.Thread(target=run_server, args=(8800,), daemon=True)
    t_8800.start()

    time.sleep(0.5)
    print("-" * 70)
    print("ACESSO ADMINISTRATIVO INICIAL (VERSÃO LIMPA):")
    print("  • Administrador TI:  admin  (senha inicial com o responsável de TI)")
    print("  * Utilize a aba 'Gestão de Usuários' no painel para cadastrar")
    print("    os membros da equipe (Farmacêutica RT, Setor de Compras, etc.)")
    print("-" * 70)
    print("Pressione Ctrl+C para encerrar o servidor.")
    print("=" * 70)

    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        print("\nEncerrando servidor e serviços em segundo plano...")
        cron_daemon.stop()
        print("Serviço encerrado.")

if __name__ == "__main__":
    main()
