# Portvakt

*English: [README.en.md](README.en.md)*

En liten menyradsapp för macOS som visar vilka dev-servrar som är igång, vem som startade dem och hur länge de har körts. Den finns för att Claude-sessioner ofta lämnar servrar igång.

## Vad den visar

- **Det Claude har startat:** allt som Claude Codes Bash-verktyg har startat och som fortfarande kör. Det gäller även processer utan port, till exempel servrar som har hängt sig och bevakningsskript.
- **Föräldralösa processer:** dev-processer vars förälder är borta, till exempel en headless Chrome eller en node-server som startades med `nohup`.
- **Det du har startat själv:** dev-servrar från en terminal eller mprocs, om de lyssnar på en port.

Allt grupperas per git-repo eller worktree. Siffran i menyraden är antalet saker som Claude har startat eller som saknar förälder. Under listan finns de öppna Claude-sessionerna, de äldsta först.

**Stäng** avslutar hela processträdet: först med SIGTERM, och efter tre sekunder med SIGKILL för det som fortfarande lever. Om en Claude-session startade jobbet märker den att det avslutades och svarar kort. Om du stänger flera samtidigt med **Stäng alla** får sessionen beskedet en gång.

## Krav

- macOS 15 eller senare.
- Swift 6.2 eller senare. Det följer med Xcode 26, eller med Command Line Tools för Xcode 26 om du inte vill ha hela Xcode (`xcode-select --install`). Kontrollera med `swift --version`.
- Claude Code behövs bara för Claude-delen. Utan det visar appen ändå föräldralösa processer och servrar som startats i en terminal.

## Installera

    git clone https://github.com/SturessonAdam/portvakt
    cd portvakt
    ./build.sh --install

Appen byggs på din egen dator, så macOS varnar inte för en okänd utvecklare. Den hamnar i `~/Applications` och lägger sig som inloggningsobjekt första gången den startar. Det går att stänga av i panelen.

macOS kan fråga en gång om appen får läsa skrivbordsmappen. Appen behöver det för att hitta git-repot som en server körs i. Svarar du nej grupperas servrarna per mapp i stället. Efter en ombyggnad kan frågan komma igen.

Uppdatera med `git pull` och sedan `./build.sh --install`.

## Ta bort

Bocka ur **Starta vid inloggning** i panelen, välj **Avsluta Portvakt** och radera `~/Applications/Portvakt.app`.

## Testa från terminalen

    .build/release/Portvakt --dump            # skriv ut det appen ser
    .build/release/Portvakt --stop <pid>      # stäng en listad uppgift via dess rot-pid
    .build/release/Portvakt --render ut.png   # rendera panelen till en bild (knappar syns som platshållare)
