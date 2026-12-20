# ReelHouse no Fedora: atualização automática pelo dnf

O `.rpm` do ReelHouse traz o repositório dnf do app (`/etc/yum.repos.d/reelhouse.repo`) e um timer do systemd
(`reelhouse-update.timer`). Depois de instalado uma vez, o Fedora mesmo traz cada versão nova:

- **Sozinho:** o timer roda 10 min depois de ligar o PC e a cada 3 h; instala a versão nova com
  `dnf upgrade reelhouse` (só o pacote do ReelHouse). Com o app aberto ele espera a próxima vez.
- **Pelo GNOME Software / `sudo dnf upgrade`:** a versão nova aparece junto com as outras atualizações do sistema.
- **Pelo app:** Preferências > Geral > Atualizações usa `pkexec dnf upgrade reelhouse` (não copia arquivos por cima de
  `/opt/reelhouse`).

## Primeira instalação (ou quem tem um .rpm antigo, sem o repositório)

```sh
sudo curl -fsSL -o /etc/yum.repos.d/reelhouse.repo https://raw.githubusercontent.com/Githyot/Reel-House/fedora-repo/reelhouse.repo
sudo dnf install --refresh reelhouse     # ou: sudo dnf upgrade --refresh reelhouse
```

Ver o timer: `systemctl list-timers reelhouse-update.timer`. Rodar agora: `sudo systemctl start reelhouse-update`.
Desligar a atualização automática: `sudo systemctl disable --now reelhouse-update.timer`.

## Como o repositório é feito

`.github/workflows/linux.yml`, job `fedora-repo`: roda numa Release (`release` = v0.9.1…) ou num disparo manual com
`fedora` = 0.9.0 (versão sem Release). O pacote (`reelhouse-VERSÃO-NÚMERO_DO_BUILD.x86_64.rpm`) vai para a pré-release
`fedora-latest` (o atualizador do app ignora pré-releases) e as listas do dnf (repodata, `createrepo_c --baseurl`
apontando para essa release) são o único commit do ramo `fedora-repo`. O número do build é o Release do rpm, então
um build novo da mesma versão também conta como atualização. O job `fedora-repo-check` instala pelo dnf num Fedora
limpo para confirmar. Pacotes sem assinatura GPG (`gpgcheck=0`), baixados por HTTPS do GitHub.
