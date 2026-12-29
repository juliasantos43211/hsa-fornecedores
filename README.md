# Hospital Santo Antônio — Sistema Web de Qualificação e Gestão de Fornecedores
> **Irmandade de Santo Antônio do Curvelo — A Nossa Santa Casa (Curvelo/MG)**  
> **Referência Técnica:** Ofício Nº 045/2026/TI/HSA | Resposta ao Ofício Nº 118/2026/FARM/HSA  
> **Solicitantes:** Ana Carolina Schmit de Lima (Farmacêutica RT) & Priscila Lessa (Coordenadora de Compras)  
> **Responsável Técnico TI:** Julia Gonçalves Santos (Gestor de TI / Bacharel em Administração)

---

## 🏥 Versão Limpa (Pronta para Operação Real)

Esta versão foi configurada sem dados de teste ou fornecedores fictícios, preservando a estrutura normativa completa do hospital e incluindo o **Módulo de Gestão de Usuários** para que o Administrador cadastre e gerencie a equipe interna do hospital.

---

## 🔑 Acesso Administrativo Inicial

- **URL de Acesso:** [http://localhost:8800/login](http://localhost:8800/login)
- **E-mail:** `admin`
- **Senha Inicial:** fornecida pelo responsável de TI

*(Após o primeiro acesso, utilize a aba **"Gestão de Usuários"** para cadastrar a Farmacêutica RT, Setor de Compras e novos administradores, ou alterar a senha padrão).*

---

## 👥 Módulo de Gestão de Usuários Hospitalares

O Administrador tem acesso à aba **"Gestão de Usuários"** no menu principal:
1. **Cadastrar Usuários:** Nome, E-mail corporativo, Perfil e Senha inicial.
   - **Administrador TI:** Acesso total a configurações, auditoria, backups e usuários.
   - **Farmacêutica RT:** Acompanhamento de documentos.
   - **Setor de Compras:** Gestão cadastral de cotações e fornecedores.
2. **Editar Dados & Redefinir Senha:** Alteração de dados cadastrais e redefinição de senhas.
3. **Ativar / Inativar Contas:** Bloqueio e reativação imediata de acessos.
4. **Excluir Usuários:** Remoção de acessos descontinuados.

---

## 🏢 Cadastro de Fornecedores e Pré-Cadastro Online

- **Pelo Hospital:** Pelo botão *"Novo Fornecedor"* no painel.
- **Pelo Próprio Fornecedor:** Pelo link *"Pré-Cadastro online"* na tela de login, onde a empresa preenche seus dados cadastrais e recebe login para anexar os documentos exigidos.

---

## 🚀 Como Iniciar o Servidor

```powershell
cd "C:\Users\Julia Santos\.gemini\antigravity\scratch\hsa-gestao-fornecedores"
python run.py
```
Acesse no navegador: **`http://localhost:8800`**
