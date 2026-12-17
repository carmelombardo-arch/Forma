# Forma

App personale per allenamento, alimentazione e misure corporee, pensata per iPhone.

## Cosa contiene
- Riepilogo con anelli, widget richiudibili, calendario degli allenamenti, acqua, passi, integratori
- Allena: schede, archivio esercizi con animazioni, serie e drop set, superserie, storico, cardio settimanale
- Cibo: diario calorie e macro, piano pasti con equivalenze, pasti ricorrenti
- Corpo: misure, importazione da Salute (file `forma-salute.txt` o `export.xml`), grafici dei progressi
- Amici, medaglie e classifica
- Tereo, il coach IA

## Installarla su iPhone (gratis)
1. Attiva GitHub Pages (vedi sotto) e apri il link in **Safari**.
2. Tocca **Condividi**, poi **Aggiungi a Home**.
3. Forma compare sulla Home con la sua icona, si apre a schermo intero e funziona anche offline.

## Pubblicare con GitHub Pages
1. Nel repository vai su Settings, poi Pages.
2. In "Build and deployment" scegli "Deploy from a branch", branch `main`, cartella `/ (root)`.
3. Dopo un minuto trovi il link in cima alla pagina Pages.

## Limiti da sapere
Forma è nata dentro Claude e alcune funzioni dipendono dai servizi di Claude:
- **Coach Tereo, analisi con IA, chat e allenamenti tra amici, classifica:** funzionano solo aprendo l'app dal link Claude.
- **Fuori da Claude** restano disponibili le schede, il diario, le misure, i grafici e l'importazione da Salute. I dati restano solo sul dispositivo, nel browser, e non si sincronizzano tra dispositivi.
- I dati personali non sono in questo repository. Per spostarli usa il backup `forma-dati.json` dall'app originale.
