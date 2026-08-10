# FiveM UDP Shield — SourceDump Store

Firewall/proxy TCP e UDP Anti-DDoS para FiveM com painel web integrado, telemetria em tempo real, blacklist, histórico, deteção automática, configuração adaptativa e logs persistentes.

## Compatibilidade

- Windows Server 2016 x64
- Windows Server 2019 x64
- Windows Server 2022 x64
- Windows Server 2025 x64

É recomendada a instalação **Desktop Experience** para abrir o painel diretamente na sessão RDP. O motor e o painel web também podem executar sem interface gráfica, mas nesse caso o administrador precisa de uma forma segura de aceder ao endereço local. Windows Server 2012/2012 R2 e sistemas de 32 bits não são aceites pelo instalador desta distribuição.

## Instalação na VPS

1. Extrai a pasta completa numa localização à tua escolha no Windows Server.
2. Clica com o botão direito em `Ligar.bat` e seleciona **Executar como administrador**.
3. Aceita o pedido de permissões do Windows.
4. A distribuição oficial inclui um executável `win-x64` autónomo: numa VPS limpa não é necessário instalar previamente .NET, Python, Node.js ou IIS. O instalador copia a aplicação para `C:\ProgramData\FiveMUdpShield`, prepara permissões e serviços do Windows, cria a regra UDP e configura o arranque automático.
5. Abre no browser da própria VPS o endereço IPv4 apresentado pelo instalador.
6. Confirma os IPs, portas e limites na página **Configuração**.
7. Com o FXServer ainda desligado, guarda a configuração e utiliza **Ligar Shield**. O Shield ocupa a porta UDP pública sem depender do jogo.
8. Abre `C:\ProgramData\FiveMUdpShield\FiveM-UDP-Shield-endpoints.cfg`, copia as linhas para o `server.cfg` e remove endpoints duplicados.
9. Inicia o FXServer na porta UDP interna gerada.

O painel utiliza automaticamente o IPv4 da interface ativa da máquina onde foi instalado. Mesmo estando ligado a essa interface, o backend rejeita pedidos cuja origem não seja a própria máquina. Não é incluído no pacote nenhum endereço do ambiente onde o projeto foi criado.

> Abre o painel no browser existente dentro da sessão RDP da VPS. O diagnóstico apresenta **Deteção executada em** e o IPv4 selecionado; o nome deve corresponder à VPS. Se aparecer o nome de outro computador, estás ligado à instalação errada.

## Atualização e remoção

- Executa `Atualizar.bat` como administrador depois de substituir ficheiros do projeto. O atualizador encerra tarefas, serviços e processos antigos do Shield, remove as regras anteriores e aguarda pela libertação das portas antes de instalar a nova versão.
- Executa `Desinstalar.bat` como administrador para remover tarefa automática e regras de firewall.
- A configuração operacional é criada na pasta de instalação, não vem incluída no pacote de distribuição.

`Ligar.bat` funciona como instalação/reinstalação limpa: encerra e remove tarefas ou serviços antigos, elimina regras anteriores, guarda uma cópia do `config.json` em `C:\ProgramData\FiveMUdpShield-Backups` e força uma nova deteção desta VPS. `Atualizar.bat` destina-se a atualizações normais e preserva a configuração atual.

O instalador regista uma tarefa persistente chamada **FiveM UDP Shield**, executada pela conta `SYSTEM` no arranque do Windows, sem depender de login RDP. A tarefa usa `StartWhenAvailable` e tenta reiniciar automaticamente o processo até 999 vezes, com intervalo de um minuto, quando ocorre uma falha inesperada. Se a proteção tiver sido confirmada e ativada antes do reboot, os proxies TCP e UDP voltam a abrir automaticamente a porta pública usando o `config.json` preservado.

O FXServer pode e deve estar desligado durante a preparação inicial. O Shield escolhe a porta pública e uma porta interna diferente sem depender do processo, da pasta ou do `server.cfg` do jogo. A procura de instalações FiveM/txAdmin serve apenas como diagnóstico opcional. A topologia padrão é Shield em UDP `30120` e FiveM interno em UDP `30121`.

Se o executável autónomo estiver ausente ou o código C# tiver sido alterado depois da publicação, o instalador ativa automaticamente o modo de desenvolvimento: descarrega localmente o SDK .NET 8 e recompila o projeto. Esta é uma contingência; a instalação normal da distribuição oficial não depende desse download.

## Configuração padrão

- IPv4 de escuta: detetado na interface de rede usada pela VPS.
- Entrada pública do Shield: porta UDP `30120` no IPv4 detetado.
- FiveM interno: porta UDP `30121` no IPv4 detetado.
- Painel administrativo: porta TCP livre a partir de `8080` no IPv4 detetado, aceitando apenas pedidos originados na própria VPS.
- Limite sustentado: `120 PPS`.
- Pico: `250 PPS`.
- Banimento mínimo padrão: `300 segundos`.

Todos estes valores podem ser alterados no painel e são adaptados à máquina durante a instalação. Não copies IPs ou caminhos de outro computador para a VPS.

## Idiomas

Português, Português do Brasil, Inglês, Francês e Alemão. A preferência fica guardada localmente no browser.

## Integridade

Os Termos e Direitos, o endereço PayPal e o endereço Discord estão protegidos por verificação de integridade. A remoção ou alteração destes elementos bloqueia o proxy e as ações do painel. Para recuperar, restaura os ficheiros oficiais e executa `Atualizar.bat`.

## Aviso técnico

O proxy deve ficar à frente do endpoint UDP do FiveM. A porta interna do jogo deve aceitar apenas tráfego local ou explicitamente autorizado. Rate limiting local complementa, mas não substitui, proteção DDoS upstream fornecida pelo alojamento.

O IP público é detetado primeiro nas interfaces da VPS e, quando necessário, através de múltiplas consultas externas diretas com o proxy do Windows desativado. Em alojamentos com NAT, VPN ou proxy obrigatório, confirma sempre no painel da empresa de alojamento qual é o endereço público que deve ser divulgado aos jogadores. Não coloques esse endereço no campo de bind se ele não pertencer diretamente à placa de rede da VPS.

## Erro de ativação

O endereço usado para bind é obtido diretamente da interface IPv4 que o Windows utiliza para encaminhar tráfego. O endereço público externo continua a ser mostrado separadamente para divulgação aos jogadores; em alojamentos com NAT, esse endereço pode ser diferente do IPv4 atribuído à interface.

A porta UDP pública deve pertencer exclusivamente ao Shield. O FXServer deve escutar noutra porta interna. Exemplo: Shield em `30120` e FXServer em `30121`. A aplicação corrige automaticamente endereços de bind incompatíveis, verifica portas ocupadas antes da ativação e apresenta no painel a causa exata da falha.

O TCP do FiveM pode continuar na porta pública porque TCP e UDP são protocolos diferentes:

```cfg
endpoint_add_tcp "IPV4-DETETADO-NA-VPS:30121"
endpoint_add_udp "IPV4-DETETADO-NA-VPS:30121"
```

O txAdmin exige que `endpoint_add_tcp` e `endpoint_add_udp` partilhem o mesmo IP e porta. Se o Shield já estiver ativo e o FXServer ainda estiver configurado para `30120`, desativa primeiro a proteção no painel, copia os dois endpoints internos produzidos automaticamente em `FiveM-UDP-Shield-endpoints.cfg`, inicia o FXServer e volta a ativar o Shield. Não mantenhas linhas de endpoint duplicadas.

## Logs

Os logs diários são guardados em `C:\ProgramData\FiveMUdpShield\logs\shield-AAAA-MM-DD.log`. Incluem arranque, configuração, firewall, pedidos da API, listeners TCP/UDP, bloqueios, reinícios e exceções. Os BATs guardam os respetivos relatórios na mesma pasta `logs`.

Distribuição gratuita — revenda proibida — créditos obrigatórios à **SourceDump Store**.
