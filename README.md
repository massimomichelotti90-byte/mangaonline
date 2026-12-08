# mangaonline

Plugin non ufficiale per [KOReader](https://github.com/koreader/koreader) che permette di cercare serie su MangaWorld e scaricare i capitoli in CBZ per leggerli sul dispositivo.

## Funzioni

- Serie aggiornate, ricerca per titolo e apertura tramite link a una serie o a un capitolo.
- Preferiti salvati sul dispositivo, con accesso all’ultimo capitolo aperto. KOReader conserva la posizione di lettura nel capitolo.
- Download dei capitoli in CBZ e accesso offline da **Capitoli scaricati**.
- Copertine della serie registrate come copertine personalizzate di KOReader. [Bookshelf](https://github.com/AndyHazz/bookshelf.koplugin) può mostrarle tramite Cover browser.

## Installazione

1. Scarica `mangaonline-v0.3.0.koplugin.zip` dalla sezione **Releases** oppure usa la cartella `mangaonline.koplugin` di questo repository.
2. Copia la cartella `mangaonline.koplugin` nella directory `plugins` della tua installazione di KOReader. Se aggiorni una versione precedente, sostituisci la cartella esistente.
3. Riavvia KOReader. Nel browser dei file, apri la scheda con l’icona a riquadri nella barra superiore. Durante la lettura, apri **Strumenti → mangaonline**.

Il nome della cartella e le impostazioni interne sono gli stessi delle versioni precedenti, così l’aggiornamento riutilizza preferiti, capitoli e posizioni di lettura.

## Copertine

Per i nuovi capitoli il plugin prova a scaricare automaticamente la copertina. Per un CBZ già scaricato tramite mangaonline, aprilo e usa **Strumenti → mangaonline → Scarica la copertina della serie**. Il CBZ e la numerazione delle pagine restano intatti. La visualizzazione in Bookshelf dipende da Cover browser.

## Compatibilità e segnalazioni

La versione minima di KOReader non è stata stabilita. La ricerca e i download richiedono una connessione e dipendono dalla struttura pubblica delle pagine di MangaWorld. In una segnalazione, indica dispositivo, versione di KOReader e passaggi per riprodurre il problema.

mangaonline è un progetto indipendente, senza affiliazione con KOReader, Bookshelf o MangaWorld. Il repository contiene il codice del plugin. Usa il plugin per i contenuti che sei autorizzato a consultare e scaricare.

## Licenza

Il codice è distribuito con licenza [GNU AGPL v3](LICENSE).
