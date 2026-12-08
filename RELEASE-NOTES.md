# mangaonline v0.4.5

## Novità dalla v0.3.0

- **Avanzamento automatico.** Voltando l’ultima pagina, mangaonline segue l’ordine di MangaWorld, scarica il capitolo successivo se necessario e lo apre in KOReader. Puoi anche usare **Capitolo successivo** dal menu del plugin durante la lettura.
- **Pulizia dei download in sequenza.** Quando il seguito si apre, il plugin elimina il CBZ del capitolo precedente a quello appena terminato, se è stato letto nella stessa sequenza. Al primo passaggio dopo un avvio manuale, non elimina alcun capitolo.
- **Nomi dei CBZ leggibili.** I nuovi download mostrano il numero del capitolo nel nome del file, inclusi i numeri decimali. I CBZ già scaricati restano accessibili con il nome originale.
- **Gestione degli errori.** Se il link al seguito manca, mangaonline controlla l’elenco capitoli della serie. Ritenta le richieste HTTPS quando la connessione scade o viene interrotta. Se il seguito non è disponibile o il download fallisce, il capitolo corrente resta aperto.
- **Icona mangaonline.** Una nuova icona a vignette identifica la scheda nella barra superiore del browser dei file di KOReader.

## Installazione

Scarica lo ZIP allegato, estrailo e sostituisci la cartella `mangaonline.koplugin` nella directory `plugins` di KOReader. Poi riavvia KOReader.
