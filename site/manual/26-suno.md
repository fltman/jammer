# Suno

Jämmer can make songs and sounds with [Suno](https://suno.com), and bring in songs from your Suno library, with your own Suno account. Each comes in on a track of its own, marked as made by Suno.

Not in 0.5.1: Suno comes with the next version. Signing in, the balance and the library were tried against the real Suno, at no cost. Two songs were made with it once, on 30 November 2026; their download met Suno's "too many downloads at once", which Jämmer now waits out. Everything else was tried against a stand-in for Suno.

## Signing in

**Jämmer › Settings… › Paid Services › Suno › Sign In…** opens Suno's own sign-in page in your browser. When you have signed in there, the page says so and the settings say **Signed in**. Jämmer gets no password: Suno gives it a sign-in that is kept in your Mac's Keychain, and **Sign Out** removes it. If Suno ends the sign-in, Jämmer says so and you sign in again in the same place.

## Making a song or a sound

**Track › Make a Song with Suno…** asks what the song is: describe it, and Suno writes the lyrics and the style. Tick **Instrumental (no vocals)** for music without singing. **Track › Make a Sound with Suno…** makes an effect, a one-shot or, with **A seamless loop**, a loop; sounds need Suno's Pro plan or higher.

*No picture yet: the sheet is shown here once a test copy of Jämmer is signed in to Suno.*

Before anything is sent, the sheet shows:

- your account's plan and its balance, in credits and downloads ("That is the balance, not the price");
- what it costs: Suno charges your plan's credits for what it makes, and each download can use one of your download credits. Suno publishes no price per song, so Jämmer can't say what it will cost;
- what Suno's terms say about use: a song downloaded on a paid plan may be used commercially, on Free and Basic only for personal use;
- a box to tick, **Jämmer doesn't know the price. Use Suno anyway**, which you tick once; it stays ticked under **Settings › Paid Services**, where **Ask Again** takes it back. The line about the price is shown every time.

**Send** takes ⌘Return; Return alone is a new line in the text. Suno makes two songs (or two sounds) for each request. Making takes a few minutes; the status bar shows it, and ⌘. stops it. Suno may already have charged for something that is stopped, and Jämmer says so.

When the files are there, each comes in on a track of its own from the playhead, named "Suno:" and the song's title, the second one muted so that you hear them one at a time. It is one undo step. If Suno made a song that couldn't be downloaded (Suno sometimes says "too many downloads at once"; Jämmer waits and tries again, longer each time), Jämmer names it, and it is in your Suno library.

## Extending a song, or covering it

Put the playhead on a clip from Suno. **Track › Extend with Suno…** continues the song from where the clip ends: write words for the continuation, or leave the field empty and Suno goes on with the song's own; tick **Instrumental (no vocals)** for none. **Track › Cover with Suno…** sings the song again in a style you write; its words are not carried over, so the cover is instrumental. Both ask like a new song, with the balance and the unknown price, and Suno makes two. An extension comes in right after the clip, a cover where the clip starts, each on a track of its own with the second muted, marked as an extension or a cover of the song. Nothing is uploaded: the song is already in your Suno library. Covering or extending audio that didn't come from Suno is not there yet.

## Suno's own stems

With the playhead on a clip from Suno, **Track › Separate Stems with Suno…** has Suno split the song into its parts: vocals and instrumental (10 credits), or 12 parts, from vocals and drums to brass and woodwinds (50 credits). Suno makes two takes of them; Jämmer brings in the first, each stem on a track of its own where the clip starts, all playing, and mutes the clip's own track, as one undo step. Each stem's download can use a download credit. **Audio › Separate Stems** does vocals, drums, bass and other on this Mac at no cost.

## Tempo and sections

With the playhead on a clip from Suno, **Track › Read Tempo and Sections from Suno** reads Suno's own analysis of the song. It costs nothing and changes nothing at Suno. Jämmer sets the tempo map from it, with the bars on Suno's downbeats, and puts a marker on each section that starts in the clip, named as Suno names it (Intro, Chorus…), as one undo step; the status bar says the tempo, the meter and the key. Suno's analysis takes a little while the first time; if it isn't ready, Jämmer says so, and you try again in a minute.

## A song as MIDI

With the playhead on a clip from Suno, **Track › Transcribe to MIDI with Suno…** has Suno write the song out as a MIDI file, a track for each instrument. It needs Suno's Premier plan and costs 10 credits when it is done (nothing for a song Suno has transcribed before); it asks first, like the others. Nothing changes in the document: when the file is there, the status bar names its instruments and their notes, and Jämmer asks where to save it.

## Importing from your Suno library

**Track › Import from Suno…** lists the newest 50 finished songs in your library. Choose one and click **Send**: it is downloaded as WAV and comes in on a track of its own from the playhead. It costs no credits, but the download can use one of your download credits, so it asks like the others.

## What Jämmer keeps with the audio

Every clip from Suno carries a mark: the song's id at Suno, its title, the plan your account had when it was downloaded, and so whether commercial use is allowed. The mark follows the audio through edits and renders. Suno's own file is kept as it came, with Suno's own marks in it, in Jämmer's media folder (**File › Storage…** shows what no document uses).

Suno's terms say that its marks and metadata must not be removed. Exporting with them is not finished yet: until it is, keep Suno's original file with what you publish.

## For other apps

Flimmer, Drömmer and Glimmer can ask Jämmer for a song or a sound, or for songs from your Suno library, through Jämmer's local agent API. The app asks you first in its own window, saying that the price is unknown, as the series' apps always do before something paid. While Jämmer works, its windows say "Making a song with Suno for Flimmer…" with a **Stop**. The app gets Suno's own WAV files back as they came, with Suno's metadata in them and the plan they were downloaded on. Nothing is opened in Jämmer for it.

An agent does the same: see the [agent guide](../agents.md) (`suno_generate`, `suno_sounds`, `suno_import`, `suno_account` and `suno_library`). It must pass `allowPaid` and `allowUnknownPrice`, since Suno publishes no price.
