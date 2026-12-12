![mangaonline by maxmike90](mangaonline-banner.webp)

# mangaonline

Plugin non ufficiale per [KOReader](https://github.com/koreader/koreader) che permette di cercare serie su MangaWorld e scaricare i capitoli in CBZ per leggerli sul dispositivo.

## Funzioni

- Serie aggiornate, ricerca per titolo e apertura tramite link a una serie o a un capitolo.
- Preferiti salvati sul dispositivo, con accesso all’ultimo capitolo aperto. KOReader conserva la posizione di lettura nel capitolo.
- Download dei capitoli in CBZ e accesso offline da **Capitoli scaricati**.
- Passaggio automatico al capitolo successivo dopo l’ultima pagina, con pulizia dei CBZ precedenti durante la lettura in sequenza.
- Copertine della serie registrate come copertine personalizzate di KOReader. [Bookshelf](https://github.com/AndyHazz/bookshelf.koplugin) può mostrarle tramite Cover browser.

## Impostazioni

- **Fonti** gestisce i cataloghi compatibili con MangaWorld.
- **‹ Indietro** torna al menu precedente del plugin.
- **Informazioni** mostra autore, versione e data della build.
- **Aggiornamenti → Controlla su GitHub** installa le nuove release stabili dopo conferma. Installa manualmente la v0.4.8 per aggiungere questa funzione.

## Installazione

1. Scarica [`mangaonline-v0.4.9.koplugin.zip`](https://github.com/massimomichelotti90-byte/mangaonline/releases/latest) dalla sezione **Releases** oppure usa la cartella `mangaonline.koplugin` di questo repository.
2. Copia la cartella `mangaonline.koplugin` nella directory `plugins` della tua installazione di KOReader. Se aggiorni una versione precedente, sostituisci la cartella esistente.
3. Riavvia KOReader. Nel browser dei file, apri la scheda con l’icona a riquadri nella barra superiore. Durante la lettura, apri **Strumenti → mangaonline**.

Il nome della cartella e le impostazioni interne sono gli stessi delle versioni precedenti, così l’aggiornamento riutilizza preferiti, capitoli e posizioni di lettura.

## Copertine

Per i nuovi capitoli il plugin prova a scaricare automaticamente la copertina. Per un CBZ già scaricato tramite mangaonline, aprilo e usa **Strumenti → mangaonline → Scarica la copertina della serie**. Il CBZ e la numerazione delle pagine restano intatti. La visualizzazione in Bookshelf dipende da Cover browser.

## Compatibilità e segnalazioni

La versione minima di KOReader non è stata stabilita. La ricerca e i download richiedono una connessione e dipendono dalla struttura pubblica delle pagine di MangaWorld. In una segnalazione, indica dispositivo, versione di KOReader e passaggi per riprodurre il problema.

mangaonline è un progetto indipendente, senza affiliazione con KOReader, Bookshelf o MangaWorld. Il repository contiene il codice del plugin. Usa il plugin per i contenuti che sei autorizzato a consultare e scaricare.

## Disclaimer e Note Legali
Questo plugin è un semplice strumento tecnico che permette di visualizzare contenuti già disponibili pubblicamente su siti web di terze parti. Lo sviluppatore non ospita, non carica e non distribuisce alcun file protetto da copyright sui propri server, né ha alcun controllo sui contenuti forniti dalle fonti esterne.

## Condizioni d'uso
L'utente è autorizzato a utilizzare questo plugin e a scaricare o leggere i capitoli solo ed esclusivamente se possiede già la copia fisica originale dei relativi volumi manga, a scopo di lettura personale o backup. Se non possiedi l'opera originale, ti invitiamo a non utilizzare questo strumento e a supportare gli autori acquistando i volumi tramite gli editori e i canali ufficiali. L'utente si assume ogni responsabilità legale derivante dall'uso improprio del plugin.

## Licenza

Il codice è distribuito con licenza [GNU AGPL v3](LICENSE).
