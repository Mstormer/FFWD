#!/usr/bin/env python3
"""Writes Player/Localization/<lang>.lproj/Localizable.strings from the tables below. MACHINE TRANSLATIONS, NOT REVIEWED by a
native speaker (2026-12-03). A key missing from a table shows in English. Edit the tables, run this, run Tools/extract-strings.py first
when strings were added. Format specifiers (%g, %@) must stay."""
import os, re
root = os.path.join(os.path.dirname(__file__), "..", "Player", "Localization")
keys = re.findall(r'^"((?:[^"\\]|\\.)*)" =', open(os.path.join(root, "en.lproj", "Localizable.strings")).read(), re.M)
K = [
"%g Minute%@","%g Second%@","%g×","A-B Loop Off","About FFWD","Add Subtitle File…","Add your OpenSubtitles account in Settings › Subtitles","AirPlay…",
"Audio Earlier by %g Seconds","Audio Later by %g Seconds","Audio Track","Audio delay %@","Audio delay isn't available for this file","Bring All to Front",
"Built-in captions can't be delayed","Can't open this address","Can't open this file","Can't save a screenshot of this","Can't save the screenshot","Chapters",
"Clear A-B Loop","Clear Playback Cache","Close","Decrease Speed by %g×","Delete","Enter Full Screen","Enter Picture in Picture","Exit Picture in Picture","Faster",
"FFWD Help","Hide Controls","Hide FFWD","Hide Others","Increase Speed by %g×","Last chapter","Looking for subtitles…","Loop","Loop end (B) must come after A",
"Loop start (A) set at %@","Looping %@","Minimize","Mute","New Audio Recording","Next Audio Track","Next Chapter","Next Frame","Next Video","No Chapters","No chapters",
"No other audio track","Off","Onboarding","Only One Audio Track","Open Most Recent","Open Recent","Open URL…","Open-Source Licenses","Open…","Picture in Picture",
"Picture in Picture couldn't start","Picture in Picture isn't available","Picture in Picture isn't possible for this video","Play","Preferred Speed (%g×)",
"Previous Chapter","Previous Frame","Previous Video","Quit FFWD","Redo","Reset Audio Delay","Reset Speed","Reset Subtitle Delay","Save Screenshot",
"Saved to Pictures/FFWD: %@","Save…","Saving screenshot…","Search Online Subtitles…","Services","Set Loop End (B)","Set Loop Start (A)","Settings…","Show All",
"Show Info","Show Playlist","Show/Hide Subtitles","Skip Back %@","Skip Forward %@","Slower","Split at Playhead","Subtitle delay %@","Subtitles",
"Subtitles Earlier by %g Seconds","Subtitles Later by %g Seconds","Subtitles Off","Subtitles On","Switching to the system player…",
"This needs a file macOS can play itself (MP4, MOV, M4V…)","Trim to Selection","Turn subtitles on first","Undo","Volume Down","Volume Up","Zoom",
]
T = {}
def lang(code, vals):
    assert len(vals) == len(K), (code, len(vals), len(K))
    T[code] = dict(zip(K, vals))

lang("de", ["%g Min.","%g Sek.","%g×","A-B-Wiederholung aus","Über FFWD","Untertiteldatei hinzufügen …","Füge dein OpenSubtitles-Konto in Einstellungen › Untertitel hinzu","AirPlay …",
"Ton %g Sekunden früher","Ton %g Sekunden später","Tonspur","Tonverzögerung %@","Tonverzögerung ist für diese Datei nicht verfügbar","Alle nach vorne bringen",
"Eingebettete Untertitel lassen sich nicht verzögern","Diese Adresse lässt sich nicht öffnen","Diese Datei lässt sich nicht öffnen","Von diesem Video kann kein Bildschirmfoto gespeichert werden","Das Bildschirmfoto konnte nicht gespeichert werden","Kapitel",
"A-B-Wiederholung löschen","Wiedergabe-Cache leeren","Schließen","Geschwindigkeit um %g× verringern","Löschen","Vollbildmodus","Bild-in-Bild starten","Bild-in-Bild beenden","Schneller",
"FFWD-Hilfe","Steuerung ausblenden","FFWD ausblenden","Andere ausblenden","Geschwindigkeit um %g× erhöhen","Letztes Kapitel","Suche nach Untertiteln …","Wiederholen","Ende (B) muss nach A liegen",
"Anfang (A) gesetzt bei %@","Wiederholung %@","Im Dock ablegen","Stummschalten","Neue Tonaufnahme","Nächste Tonspur","Nächstes Kapitel","Nächstes Einzelbild","Nächstes Video","Keine Kapitel","Keine Kapitel",
"Keine weitere Tonspur","Aus","Einführung","Nur eine Tonspur","Zuletzt geöffnetes öffnen","Benutzte Dokumente","URL öffnen …","Open-Source-Lizenzen","Öffnen …","Bild-in-Bild",
"Bild-in-Bild konnte nicht gestartet werden","Bild-in-Bild ist nicht verfügbar","Bild-in-Bild ist für dieses Video nicht möglich","Wiedergabe","Bevorzugte Geschwindigkeit (%g×)",
"Vorheriges Kapitel","Vorheriges Einzelbild","Vorheriges Video","FFWD beenden","Wiederholen","Tonverzögerung zurücksetzen","Geschwindigkeit zurücksetzen","Untertitelverzögerung zurücksetzen","Bildschirmfoto sichern",
"Gesichert in Bilder/FFWD: %@","Sichern …","Bildschirmfoto wird gesichert …","Online-Untertitel suchen …","Dienste","Ende der Schleife (B) setzen","Anfang der Schleife (A) setzen","Einstellungen …","Alle einblenden",
"Informationen einblenden","Playlist einblenden","Untertitel ein-/ausblenden","%@ zurück","%@ vor","Langsamer","An der Abspielposition teilen","Untertitelverzögerung %@","Untertitel",
"Untertitel %g Sekunden früher","Untertitel %g Sekunden später","Untertitel aus","Untertitel ein","Wechsel zum Systemplayer …",
"Dafür wird eine Datei benötigt, die macOS selbst abspielen kann (MP4, MOV, M4V …)","Auf Auswahl kürzen","Schalte zuerst die Untertitel ein","Widerrufen","Leiser","Lauter","Zoomen"])

lang("fr", ["%g min","%g s","%g×","Boucle A-B désactivée","À propos de FFWD","Ajouter un fichier de sous-titres…","Ajoutez votre compte OpenSubtitles dans Réglages › Sous-titres","AirPlay…",
"Son %g secondes plus tôt","Son %g secondes plus tard","Piste audio","Décalage audio %@","Le décalage audio n’est pas disponible pour ce fichier","Tout ramener au premier plan",
"Les sous-titres intégrés ne peuvent pas être décalés","Impossible d’ouvrir cette adresse","Impossible d’ouvrir ce fichier","Impossible d’enregistrer une capture de cette vidéo","Impossible d’enregistrer la capture","Chapitres",
"Effacer la boucle A-B","Effacer le cache de lecture","Fermer","Diminuer la vitesse de %g×","Supprimer","Passer en plein écran","Activer l’image dans l’image","Quitter l’image dans l’image","Plus rapide",
"Aide de FFWD","Masquer les commandes","Masquer FFWD","Masquer les autres","Augmenter la vitesse de %g×","Dernier chapitre","Recherche de sous-titres…","Boucle","La fin (B) doit se trouver après A",
"Début (A) défini à %@","Boucle %@","Placer dans le Dock","Couper le son","Nouvel enregistrement audio","Piste audio suivante","Chapitre suivant","Image suivante","Vidéo suivante","Aucun chapitre","Aucun chapitre",
"Aucune autre piste audio","Désactivés","Présentation","Une seule piste audio","Ouvrir le plus récent","Ouvrir récent","Ouvrir une URL…","Licences open source","Ouvrir…","Image dans l’image",
"L’image dans l’image n’a pas pu démarrer","L’image dans l’image n’est pas disponible","L’image dans l’image n’est pas possible pour cette vidéo","Lecture","Vitesse préférée (%g×)",
"Chapitre précédent","Image précédente","Vidéo précédente","Quitter FFWD","Rétablir","Réinitialiser le décalage audio","Réinitialiser la vitesse","Réinitialiser le décalage des sous-titres","Enregistrer une capture d’écran",
"Enregistré dans Images/FFWD : %@","Enregistrer…","Enregistrement de la capture…","Rechercher des sous-titres en ligne…","Services","Définir la fin de la boucle (B)","Définir le début de la boucle (A)","Réglages…","Tout afficher",
"Afficher les informations","Afficher la liste de lecture","Afficher/masquer les sous-titres","Reculer de %@","Avancer de %@","Plus lent","Diviser à la position de lecture","Décalage des sous-titres %@","Sous-titres",
"Sous-titres %g secondes plus tôt","Sous-titres %g secondes plus tard","Sous-titres désactivés","Sous-titres activés","Passage au lecteur du système…",
"Il faut un fichier que macOS peut lire lui-même (MP4, MOV, M4V…)","Rogner à la sélection","Activez d’abord les sous-titres","Annuler","Volume −","Volume +","Zoom"])

lang("es", ["%g min","%g s","%g×","Bucle A-B desactivado","Acerca de FFWD","Añadir archivo de subtítulos…","Añade tu cuenta de OpenSubtitles en Ajustes › Subtítulos","AirPlay…",
"Audio %g segundos antes","Audio %g segundos después","Pista de audio","Retraso de audio %@","El retraso de audio no está disponible para este archivo","Traer todo al frente",
"Los subtítulos integrados no se pueden retrasar","No se puede abrir esta dirección","No se puede abrir este archivo","No se puede guardar una captura de este vídeo","No se puede guardar la captura","Capítulos",
"Quitar bucle A-B","Vaciar caché de reproducción","Cerrar","Reducir velocidad en %g×","Eliminar","Entrar en pantalla completa","Activar imagen en imagen","Salir de imagen en imagen","Más rápido",
"Ayuda de FFWD","Ocultar controles","Ocultar FFWD","Ocultar otros","Aumentar velocidad en %g×","Último capítulo","Buscando subtítulos…","Repetir","El final (B) debe ir después de A",
"Inicio (A) fijado en %@","Repitiendo %@","Minimizar","Silenciar","Nueva grabación de audio","Siguiente pista de audio","Capítulo siguiente","Fotograma siguiente","Vídeo siguiente","Sin capítulos","Sin capítulos",
"No hay otra pista de audio","Desactivados","Introducción","Solo una pista de audio","Abrir el más reciente","Abrir reciente","Abrir URL…","Licencias de código abierto","Abrir…","Imagen en imagen",
"No se pudo iniciar imagen en imagen","Imagen en imagen no está disponible","Imagen en imagen no es posible con este vídeo","Reproducir","Velocidad preferida (%g×)",
"Capítulo anterior","Fotograma anterior","Vídeo anterior","Salir de FFWD","Rehacer","Restablecer retraso de audio","Restablecer velocidad","Restablecer retraso de subtítulos","Guardar captura de pantalla",
"Guardada en Imágenes/FFWD: %@","Guardar…","Guardando captura…","Buscar subtítulos en línea…","Servicios","Fijar final del bucle (B)","Fijar inicio del bucle (A)","Ajustes…","Mostrar todo",
"Mostrar información","Mostrar lista de reproducción","Mostrar/ocultar subtítulos","Retroceder %@","Avanzar %@","Más lento","Dividir en la posición de reproducción","Retraso de subtítulos %@","Subtítulos",
"Subtítulos %g segundos antes","Subtítulos %g segundos después","Subtítulos desactivados","Subtítulos activados","Cambiando al reproductor del sistema…",
"Se necesita un archivo que macOS pueda reproducir por sí mismo (MP4, MOV, M4V…)","Recortar a la selección","Activa primero los subtítulos","Deshacer","Bajar volumen","Subir volumen","Zoom"])

lang("it", ["%g min","%g s","%g×","Ripetizione A-B disattivata","Informazioni su FFWD","Aggiungi file dei sottotitoli…","Aggiungi il tuo account OpenSubtitles in Impostazioni › Sottotitoli","AirPlay…",
"Audio %g secondi prima","Audio %g secondi dopo","Traccia audio","Ritardo audio %@","Il ritardo audio non è disponibile per questo file","Porta tutto in primo piano",
"I sottotitoli incorporati non possono essere ritardati","Impossibile aprire questo indirizzo","Impossibile aprire questo file","Impossibile salvare un’istantanea di questo video","Impossibile salvare l’istantanea","Capitoli",
"Cancella ripetizione A-B","Svuota cache di riproduzione","Chiudi","Riduci velocità di %g×","Elimina","Attiva schermo intero","Attiva Picture in Picture","Esci da Picture in Picture","Più veloce",
"Aiuto di FFWD","Nascondi controlli","Nascondi FFWD","Nascondi altre","Aumenta velocità di %g×","Ultimo capitolo","Ricerca dei sottotitoli…","Ripeti","La fine (B) deve venire dopo A",
"Inizio (A) impostato a %@","Ripetizione %@","Riduci a icona","Silenzia","Nuova registrazione audio","Traccia audio successiva","Capitolo successivo","Fotogramma successivo","Video successivo","Nessun capitolo","Nessun capitolo",
"Nessun’altra traccia audio","Disattivati","Introduzione","Una sola traccia audio","Apri il più recente","Apri recenti","Apri URL…","Licenze open source","Apri…","Picture in Picture",
"Impossibile avviare Picture in Picture","Picture in Picture non è disponibile","Picture in Picture non è possibile per questo video","Riproduci","Velocità preferita (%g×)",
"Capitolo precedente","Fotogramma precedente","Video precedente","Esci da FFWD","Ripeti","Azzera ritardo audio","Azzera velocità","Azzera ritardo sottotitoli","Salva istantanea",
"Salvata in Immagini/FFWD: %@","Salva…","Salvataggio dell’istantanea…","Cerca sottotitoli online…","Servizi","Imposta fine della ripetizione (B)","Imposta inizio della ripetizione (A)","Impostazioni…","Mostra tutto",
"Mostra informazioni","Mostra playlist","Mostra/nascondi sottotitoli","Indietro di %@","Avanti di %@","Più lento","Dividi alla posizione di riproduzione","Ritardo sottotitoli %@","Sottotitoli",
"Sottotitoli %g secondi prima","Sottotitoli %g secondi dopo","Sottotitoli disattivati","Sottotitoli attivati","Passaggio al lettore di sistema…",
"Serve un file che macOS può riprodurre da solo (MP4, MOV, M4V…)","Ritaglia sulla selezione","Attiva prima i sottotitoli","Annulla","Abbassa volume","Alza volume","Zoom"])

lang("pt-BR", ["%g min","%g s","%g×","Repetição A-B desativada","Sobre o FFWD","Adicionar arquivo de legendas…","Adicione sua conta do OpenSubtitles em Ajustes › Legendas","AirPlay…",
"Áudio %g segundos mais cedo","Áudio %g segundos mais tarde","Faixa de áudio","Atraso do áudio %@","O atraso do áudio não está disponível para este arquivo","Trazer Tudo para a Frente",
"Legendas incorporadas não podem ser atrasadas","Não foi possível abrir este endereço","Não foi possível abrir este arquivo","Não foi possível salvar uma captura deste vídeo","Não foi possível salvar a captura","Capítulos",
"Limpar repetição A-B","Limpar cache de reprodução","Fechar","Diminuir velocidade em %g×","Apagar","Entrar em tela cheia","Entrar em Picture in Picture","Sair de Picture in Picture","Mais rápido",
"Ajuda do FFWD","Ocultar controles","Ocultar FFWD","Ocultar Outros","Aumentar velocidade em %g×","Último capítulo","Procurando legendas…","Repetir","O fim (B) deve vir depois de A",
"Início (A) definido em %@","Repetindo %@","Minimizar","Silenciar","Nova gravação de áudio","Próxima faixa de áudio","Próximo capítulo","Próximo quadro","Próximo vídeo","Sem capítulos","Sem capítulos",
"Nenhuma outra faixa de áudio","Desativadas","Introdução","Apenas uma faixa de áudio","Abrir o mais recente","Abrir recente","Abrir URL…","Licenças de código aberto","Abrir…","Picture in Picture",
"Não foi possível iniciar Picture in Picture","Picture in Picture não está disponível","Picture in Picture não é possível para este vídeo","Reproduzir","Velocidade preferida (%g×)",
"Capítulo anterior","Quadro anterior","Vídeo anterior","Encerrar FFWD","Refazer","Redefinir atraso do áudio","Redefinir velocidade","Redefinir atraso das legendas","Salvar captura de tela",
"Salva em Imagens/FFWD: %@","Salvar…","Salvando captura…","Buscar legendas on-line…","Serviços","Definir fim da repetição (B)","Definir início da repetição (A)","Ajustes…","Mostrar Tudo",
"Mostrar informações","Mostrar playlist","Mostrar/ocultar legendas","Voltar %@","Avançar %@","Mais lento","Dividir na posição de reprodução","Atraso das legendas %@","Legendas",
"Legendas %g segundos mais cedo","Legendas %g segundos mais tarde","Legendas desativadas","Legendas ativadas","Mudando para o player do sistema…",
"É preciso um arquivo que o macOS consiga reproduzir sozinho (MP4, MOV, M4V…)","Cortar para a seleção","Ative as legendas primeiro","Desfazer","Diminuir volume","Aumentar volume","Zoom"])

lang("ja", ["%g 分","%g 秒","%g×","ABリピートをオフにしました","FFWDについて","字幕ファイルを追加…","設定 › 字幕でOpenSubtitlesアカウントを追加してください","AirPlay…",
"音声を%g秒早める","音声を%g秒遅らせる","オーディオトラック","音声の遅延 %@","このファイルでは音声の遅延は使用できません","すべてを手前に移動",
"内蔵の字幕は遅延できません","このアドレスを開けません","このファイルを開けません","このビデオのスクリーンショットを保存できません","スクリーンショットを保存できません","チャプター",
"ABリピートを解除","再生キャッシュを消去","閉じる","速度を%g×下げる","削除","フルスクリーンにする","ピクチャインピクチャを開始","ピクチャインピクチャを終了","速く",
"FFWDヘルプ","コントロールを隠す","FFWDを隠す","ほかを隠す","速度を%g×上げる","最後のチャプター","字幕を検索中…","ループ","終了点(B)は開始点(A)より後にしてください",
"開始点(A)を%@に設定しました","%@をループ中","しまう","ミュート","新規オーディオ録音","次のオーディオトラック","次のチャプター","次のフレーム","次のビデオ","チャプターなし","チャプターなし",
"ほかのオーディオトラックはありません","オフ","ようこそ","オーディオトラックは1つだけです","最近のものを開く","最近使った項目を開く","URLを開く…","オープンソースライセンス","開く…","ピクチャインピクチャ",
"ピクチャインピクチャを開始できませんでした","ピクチャインピクチャは使用できません","このビデオではピクチャインピクチャを使用できません","再生","お気に入りの速度 (%g×)",
"前のチャプター","前のフレーム","前のビデオ","FFWDを終了","やり直す","音声の遅延をリセット","速度をリセット","字幕の遅延をリセット","スクリーンショットを保存",
"ピクチャ/FFWDに保存しました: %@","保存…","スクリーンショットを保存中…","オンラインで字幕を検索…","サービス","ループの終了点(B)を設定","ループの開始点(A)を設定","設定…","すべてを表示",
"情報を表示","プレイリストを表示","字幕を表示/非表示","%@戻る","%@進む","遅く","再生位置で分割","字幕の遅延 %@","字幕",
"字幕を%g秒早める","字幕を%g秒遅らせる","字幕オフ","字幕オン","システムプレーヤーに切り替えています…",
"macOS自体が再生できるファイル(MP4、MOV、M4Vなど)が必要です","選択範囲にトリミング","先に字幕をオンにしてください","取り消す","音量を下げる","音量を上げる","拡大/縮小"])

lang("ko", ["%g분","%g초","%g×","A-B 반복 해제됨","FFWD 정보","자막 파일 추가…","설정 › 자막에서 OpenSubtitles 계정을 추가하세요","AirPlay…",
"오디오 %g초 앞당기기","오디오 %g초 늦추기","오디오 트랙","오디오 지연 %@","이 파일에서는 오디오 지연을 사용할 수 없음","모두 앞으로 가져오기",
"내장 자막은 지연할 수 없음","이 주소를 열 수 없음","이 파일을 열 수 없음","이 비디오의 스크린샷을 저장할 수 없음","스크린샷을 저장할 수 없음","챕터",
"A-B 반복 지우기","재생 캐시 지우기","닫기","속도 %g× 낮추기","삭제","전체 화면 시작","화면 속 화면 시작","화면 속 화면 종료","더 빠르게",
"FFWD 도움말","컨트롤 가리기","FFWD 가리기","다른 앱 가리기","속도 %g× 높이기","마지막 챕터","자막 찾는 중…","반복","종료점(B)은 시작점(A) 이후여야 함",
"시작점(A)을 %@에 설정함","%@ 반복 중","최소화","음소거","새 오디오 녹음","다음 오디오 트랙","다음 챕터","다음 프레임","다음 비디오","챕터 없음","챕터 없음",
"다른 오디오 트랙 없음","끔","온보딩","오디오 트랙이 하나뿐임","가장 최근 항목 열기","최근 항목 열기","URL 열기…","오픈 소스 라이선스","열기…","화면 속 화면",
"화면 속 화면을 시작할 수 없음","화면 속 화면을 사용할 수 없음","이 비디오는 화면 속 화면을 사용할 수 없음","재생","선호 속도 (%g×)",
"이전 챕터","이전 프레임","이전 비디오","FFWD 종료","실행 복귀","오디오 지연 재설정","속도 재설정","자막 지연 재설정","스크린샷 저장",
"사진/FFWD에 저장됨: %@","저장…","스크린샷 저장 중…","온라인 자막 검색…","서비스","반복 종료점(B) 설정","반복 시작점(A) 설정","설정…","모두 보기",
"정보 보기","재생 목록 보기","자막 보기/가리기","%@ 뒤로","%@ 앞으로","더 느리게","재생 위치에서 나누기","자막 지연 %@","자막",
"자막 %g초 앞당기기","자막 %g초 늦추기","자막 끔","자막 켬","시스템 플레이어로 전환하는 중…",
"macOS가 직접 재생할 수 있는 파일(MP4, MOV, M4V…)이 필요함","선택 영역으로 자르기","먼저 자막을 켜세요","실행 취소","음량 줄이기","음량 키우기","확대/축소"])

lang("zh-Hans", ["%g 分钟","%g 秒","%g×","已关闭 A-B 循环","关于 FFWD","添加字幕文件…","请在“设置 › 字幕”中添加你的 OpenSubtitles 账户","隔空播放…",
"音频提前 %g 秒","音频延后 %g 秒","音轨","音频延迟 %@","此文件无法使用音频延迟","全部置于顶层",
"内嵌字幕无法延迟","无法打开此地址","无法打开此文件","无法保存此视频的截图","无法保存截图","章节",
"清除 A-B 循环","清除播放缓存","关闭","速度降低 %g×","删除","进入全屏幕","进入画中画","退出画中画","更快",
"FFWD 帮助","隐藏控件","隐藏 FFWD","隐藏其他","速度提高 %g×","最后一章","正在查找字幕…","循环","终点 (B) 必须在 A 之后",
"起点 (A) 已设为 %@","正在循环 %@","最小化","静音","新建录音","下一音轨","下一章","下一帧","下一个视频","无章节","无章节",
"没有其他音轨","关","新手引导","只有一条音轨","打开最近的","打开最近使用的项目","打开 URL…","开源许可证","打开…","画中画",
"无法启动画中画","画中画不可用","此视频无法使用画中画","播放","偏好速度 (%g×)",
"上一章","上一帧","上一个视频","退出 FFWD","重做","重置音频延迟","重置速度","重置字幕延迟","保存截图",
"已存储到“图片/FFWD”：%@","存储…","正在保存截图…","搜索在线字幕…","服务","设置循环终点 (B)","设置循环起点 (A)","设置…","全部显示",
"显示简介","显示播放列表","显示/隐藏字幕","后退 %@","前进 %@","更慢","在播放位置拆分","字幕延迟 %@","字幕",
"字幕提前 %g 秒","字幕延后 %g 秒","字幕已关闭","字幕已开启","正在切换到系统播放器…",
"需要 macOS 自身可播放的文件（MP4、MOV、M4V…）","修剪到所选部分","请先开启字幕","撤销","调低音量","调高音量","缩放"])


# --- Review fixes (independent review 2026-12-03) ---
def put(code, d): T[code].update(d)
SEC = ["Audio Earlier by %g Seconds", "Audio Later by %g Seconds", "Subtitles Earlier by %g Seconds", "Subtitles Later by %g Seconds"]

put("de", {"Set Loop Start (A)": "Anfang der Wiederholung (A) setzen", "Set Loop End (B)": "Ende der Wiederholung (B) setzen",
  "Enter Full Screen": "Vollbildmodus aktivieren", "Open Most Recent": "Zuletzt benutztes öffnen", "Loop": "Wiederholung",
  "Hide Controls": "Steuerelemente ausblenden", "Loop On": "Wiederholung ein", "Loop Off": "Wiederholung aus",
  "Audio Earlier by %g Seconds": "Ton %g s früher", "Audio Later by %g Seconds": "Ton %g s später",
  "Subtitles Earlier by %g Seconds": "Untertitel %g s früher", "Subtitles Later by %g Seconds": "Untertitel %g s später"})
put("fr", {"Volume Down": "Diminuer le volume", "Volume Up": "Augmenter le volume", "Loop": "Lecture en boucle",
  "Loop On": "Lecture en boucle activée", "Loop Off": "Lecture en boucle désactivée",
  "Audio Earlier by %g Seconds": "Audio %g s plus tôt", "Audio Later by %g Seconds": "Audio %g s plus tard",
  "Subtitles Earlier by %g Seconds": "Sous-titres %g s plus tôt", "Subtitles Later by %g Seconds": "Sous-titres %g s plus tard"})
put("es", {"A-B Loop Off": "Repetición A-B desactivada", "Clear A-B Loop": "Quitar repetición A-B", "Set Loop Start (A)": "Fijar inicio de la repetición (A)",
  "Set Loop End (B)": "Fijar final de la repetición (B)", "Next Audio Track": "Pista de audio siguiente", "Loop On": "Repetición activada", "Loop Off": "Repetición desactivada",
  "Audio Earlier by %g Seconds": "Audio %g s antes", "Audio Later by %g Seconds": "Audio %g s después",
  "Subtitles Earlier by %g Seconds": "Subtítulos %g s antes", "Subtitles Later by %g Seconds": "Subtítulos %g s después"})
put("it", {"Save Screenshot": "Salva schermata", "Saving screenshot…": "Salvataggio della schermata…", "Can't save the screenshot": "Impossibile salvare la schermata",
  "Can't save a screenshot of this": "Impossibile salvare una schermata di questo video", "Loop On": "Ripetizione attivata", "Loop Off": "Ripetizione disattivata",
  "Audio Earlier by %g Seconds": "Audio %g s prima", "Audio Later by %g Seconds": "Audio %g s dopo",
  "Subtitles Earlier by %g Seconds": "Sottotitoli %g s prima", "Subtitles Later by %g Seconds": "Sottotitoli %g s dopo"})
put("ja", {"Preferred Speed (%g×)": "優先する速度 (%g×)", "Loop": "リピート", "Set Loop Start (A)": "リピートの開始点(A)を設定", "Set Loop End (B)": "リピートの終了点(B)を設定",
  "Looping %@": "%@をリピート中", "A-B Loop Off": "A-Bリピートをオフにしました", "Clear A-B Loop": "A-Bリピートを解除", "Loop On": "リピートオン", "Loop Off": "リピートオフ",
  "Loop start (A) set at %@": "開始点(A)を%@に設定しました", "Loop end (B) must come after A": "終了点(B)は開始点(A)より後にしてください",
  "%g Minute%@": "%g分", "%g Second%@": "%g秒", "Audio Track": "オーディオトラック", "Audio delay %@": "オーディオの遅延 %@",
  "Audio delay isn't available for this file": "このファイルではオーディオの遅延は使用できません",
  "Audio Earlier by %g Seconds": "オーディオを%g秒早める", "Audio Later by %g Seconds": "オーディオを%g秒遅らせる",
  "Reset Audio Delay": "オーディオの遅延をリセット", "Next Audio Track": "次のオーディオトラック", "No other audio track": "ほかのオーディオトラックはありません",
  "Only One Audio Track": "オーディオトラックは1つだけです", "Onboarding": "はじめに"})
put("ko", {"Can't open this address": "이 주소를 열 수 없습니다", "Can't open this file": "이 파일을 열 수 없습니다",
  "Can't save a screenshot of this": "이 비디오의 스크린샷을 저장할 수 없습니다", "Can't save the screenshot": "스크린샷을 저장할 수 없습니다",
  "Picture in Picture couldn't start": "화면 속 화면을 시작할 수 없습니다", "Picture in Picture isn't available": "화면 속 화면을 사용할 수 없습니다",
  "Picture in Picture isn't possible for this video": "이 비디오는 화면 속 화면을 사용할 수 없습니다", "Audio delay isn't available for this file": "이 파일에서는 오디오 지연을 사용할 수 없습니다",
  "Built-in captions can't be delayed": "내장 자막은 지연할 수 없습니다", "Loop end (B) must come after A": "종료점(B)은 시작점(A) 이후여야 합니다",
  "This needs a file macOS can play itself (MP4, MOV, M4V…)": "macOS가 직접 재생할 수 있는 파일(MP4, MOV, M4V…)이 필요합니다",
  "Volume Down": "음량 낮추기", "Volume Up": "음량 높이기", "Hide Others": "다른 항목 가리기", "Onboarding": "시작하기", "Split at Playhead": "재생 위치에서 분할",
  "Loop On": "반복 켬", "Loop Off": "반복 끔"})
put("zh-Hans", {"Show Info": "显示信息", "Save Screenshot": "存储截图", "Saving screenshot…": "正在存储截图…", "Can't save the screenshot": "无法存储截图",
  "Can't save a screenshot of this": "无法存储此视频的截图", "Loop": "循环播放", "Loop On": "循环播放已开启", "Loop Off": "循环播放已关闭"})

# pt-BR: menu commands in Apple's Title Case, HUD and alert text stays in sentence case; Retroceder pairs with Avançar
PT_MENU = ["Add Subtitle File…", "Audio Earlier by %g Seconds", "Audio Later by %g Seconds", "Audio Track", "Chapters", "Clear A-B Loop", "Clear Playback Cache",
  "Decrease Speed by %g×", "Enter Picture in Picture", "Exit Picture in Picture", "Faster", "Hide Controls", "Increase Speed by %g×", "Next Audio Track", "Next Chapter",
  "Next Frame", "Next Video", "Open Most Recent", "Open Recent", "Open URL…", "Preferred Speed (%g×)", "Previous Chapter", "Previous Frame", "Previous Video",
  "Reset Audio Delay", "Reset Speed", "Reset Subtitle Delay", "Save Screenshot", "Search Online Subtitles…", "Set Loop End (B)", "Set Loop Start (A)", "Show Info",
  "Show Playlist", "Show/Hide Subtitles", "Skip Back %@", "Skip Forward %@", "Slower", "Split at Playhead", "Subtitles Earlier by %g Seconds", "Subtitles Later by %g Seconds",
  "Trim to Selection", "Volume Down", "Volume Up", "New Audio Recording", "Enter Full Screen", "Loop"]
put("pt-BR", {"Skip Back %@": "Retroceder %@", "Loop On": "Repetição ativada", "Loop Off": "Repetição desativada",
  "Audio Earlier by %g Seconds": "Áudio %g s mais cedo", "Audio Later by %g Seconds": "Áudio %g s mais tarde",
  "Subtitles Earlier by %g Seconds": "Legendas %g s mais cedo", "Subtitles Later by %g Seconds": "Legendas %g s mais tarde"})
SMALL = {"de", "da", "do", "das", "dos", "a", "o", "e", "em", "para", "no", "na", "ao", "à", "ou", "s"}
def title_case(v):
    out = []
    for i, w in enumerate(v.split(" ")):
        core = re.sub(r"^[^\wÀ-ÿ]*", "", w)
        out.append(w if (i and core.lower() in SMALL) or not core[:1].isalpha() or "%" in w else w.replace(core[:1], core[:1].upper(), 1))
    return " ".join(out)
for k in PT_MENU: T["pt-BR"][k] = title_case(T["pt-BR"][k])

NEW = {
"Controls Hidden": ["Steuerelemente ausgeblendet","Commandes masquées","Controles ocultos","Controlli nascosti","Controles ocultos","コントロールを非表示","컨트롤 가림","控件已隐藏"],
"Controls Shown": ["Steuerelemente eingeblendet","Commandes affichées","Controles visibles","Controlli visibili","Controles visíveis","コントロールを表示","컨트롤 표시","控件已显示"],
"Playlist Shown": ["Playlist eingeblendet","Liste de lecture affichée","Lista de reproducción visible","Playlist visibile","Playlist visível","プレイリストを表示","재생 목록 표시","播放列表已显示"],
"Playlist Hidden": ["Playlist ausgeblendet","Liste de lecture masquée","Lista de reproducción oculta","Playlist nascosta","Playlist oculta","プレイリストを非表示","재생 목록 가림","播放列表已隐藏"],
"Info On": ["Informationen ein","Informations activées","Información activada","Informazioni attivate","Informações ativadas","情報オン","정보 켬","信息已开启"],
"Info Off": ["Informationen aus","Informations désactivées","Información desactivada","Informazioni disattivate","Informações desativadas","情報オフ","정보 끔","信息已关闭"],
"Subtitles: %@": ["Untertitel: %@","Sous-titres : %@","Subtítulos: %@","Sottotitoli: %@","Legendas: %@","字幕: %@","자막: %@","字幕：%@"],
"Picture in Picture Off": ["Bild-in-Bild aus","Image dans l’image désactivée","Imagen en imagen desactivada","Picture in Picture disattivato","Picture in Picture desativado","ピクチャインピクチャオフ","화면 속 화면 끔","画中画已关闭"],
"Playing in Picture in Picture": ["Wiedergabe in Bild-in-Bild","Lecture en image dans l’image","Reproduciendo en imagen en imagen","Riproduzione in Picture in Picture","Reproduzindo em Picture in Picture","ピクチャインピクチャで再生中","화면 속 화면으로 재생 중","正在画中画中播放"],
"Picture in Picture needs a video with a picture": ["Bild-in-Bild braucht ein Video mit Bild","L’image dans l’image nécessite une vidéo avec image","Imagen en imagen necesita un vídeo con imagen","Picture in Picture richiede un video con immagine","Picture in Picture precisa de um vídeo com imagem","ピクチャインピクチャには映像のあるビデオが必要です","화면 속 화면에는 화면이 있는 비디오가 필요합니다","画中画需要带画面的视频"],
}
for _k, _vals in NEW.items():
    for _code, _v in zip(["de","fr","es","it","pt-BR","ja","ko","zh-Hans"], _vals): T[_code][_k] = _v

NEW2 = {
"Info Pinned": ["Informationen angeheftet","Informations épinglées","Información fijada","Informazioni fissate","Informações fixadas","情報を固定","정보 고정됨","信息已固定"],
"Info Unpinned": ["Informationen gelöst","Informations détachées","Información sin fijar","Informazioni non più fissate","Informações desafixadas","情報の固定を解除","정보 고정 해제됨","信息已取消固定"],
"Controls Pinned": ["Steuerelemente angeheftet","Commandes épinglées","Controles fijados","Controlli fissati","Controles fixados","コントロールを固定","컨트롤 고정됨","控件已固定"],
"Controls Unpinned": ["Steuerelemente gelöst","Commandes détachées","Controles sin fijar","Controlli non più fissati","Controles desafixados","コントロールの固定を解除","컨트롤 고정 해제됨","控件已取消固定"],
"Pin Info": ["Informationen anheften","Épingler les informations","Fijar información","Fissa informazioni","Fixar Informações","情報を固定","정보 고정","固定信息"],
"Unpin Info": ["Informationen lösen","Détacher les informations","Dejar de fijar información","Rilascia informazioni","Desafixar Informações","情報の固定を解除","정보 고정 해제","取消固定信息"],
"Pin Controls": ["Steuerelemente anheften","Épingler les commandes","Fijar controles","Fissa controlli","Fixar Controles","コントロールを固定","컨트롤 고정","固定控件"],
"Unpin Controls": ["Steuerelemente lösen","Détacher les commandes","Dejar de fijar controles","Rilascia controlli","Desafixar Controles","コントロールの固定を解除","컨트롤 고정 해제","取消固定控件"],
"Muted": ["Stumm","Son coupé","Silenciado","Audio disattivato","Sem som","ミュート中","음소거됨","已静音"],
}
for _k, _vals in NEW2.items():
    for _code, _v in zip(["de","fr","es","it","pt-BR","ja","ko","zh-Hans"], _vals): T[_code][_k] = _v

NEW3 = {
"This is a web page, not a video file. Install yt-dlp (brew install yt-dlp) to play YouTube links.": ["Das ist eine Webseite, keine Videodatei. Installiere yt-dlp (brew install yt-dlp), um YouTube-Links abzuspielen.","Ceci est une page web, pas un fichier vidéo. Installez yt-dlp (brew install yt-dlp) pour lire les liens YouTube.","Esto es una página web, no un archivo de vídeo. Instala yt-dlp (brew install yt-dlp) para reproducir enlaces de YouTube.","Questa è una pagina web, non un file video. Installa yt-dlp (brew install yt-dlp) per riprodurre i link di YouTube.","Esta é uma página da web, não um arquivo de vídeo. Instale o yt-dlp (brew install yt-dlp) para reproduzir links do YouTube.","これはウェブページで、ビデオファイルではありません。YouTubeのリンクを再生するにはyt-dlp (brew install yt-dlp) をインストールしてください。","이것은 비디오 파일이 아니라 웹 페이지입니다. YouTube 링크를 재생하려면 yt-dlp(brew install yt-dlp)를 설치하세요.","这是网页，不是视频文件。请安装 yt-dlp（brew install yt-dlp）以播放 YouTube 链接。"],
"Finding the video…": ["Video wird gesucht …","Recherche de la vidéo…","Buscando el vídeo…","Ricerca del video…","Procurando o vídeo…","ビデオを検索中…","비디오 찾는 중…","正在查找视频…"],
"yt-dlp couldn't find a video at this address": ["yt-dlp hat unter dieser Adresse kein Video gefunden","yt-dlp n’a trouvé aucune vidéo à cette adresse","yt-dlp no encontró ningún vídeo en esta dirección","yt-dlp non ha trovato alcun video a questo indirizzo","O yt-dlp não encontrou nenhum vídeo neste endereço","yt-dlpはこのアドレスでビデオを見つけられませんでした","yt-dlp가 이 주소에서 비디오를 찾지 못했습니다","yt-dlp 在此地址未找到视频"],
}
for _k, _vals in NEW3.items():
    for _code, _v in zip(["de","fr","es","it","pt-BR","ja","ko","zh-Hans"], _vals): T[_code][_k] = _v

NEW4 = {
"Not opened: the page needs yt-dlp": ["Nicht geöffnet: Die Seite braucht yt-dlp","Non ouvert : la page nécessite yt-dlp","No se abrió: la página necesita yt-dlp","Non aperto: la pagina richiede yt-dlp","Não aberto: a página precisa do yt-dlp","開けませんでした：このページにはyt-dlpが必要です","열지 못함: 이 페이지에는 yt-dlp가 필요합니다","未打开：此页面需要 yt-dlp"],
}
for _k, _vals in NEW4.items():
    for _code, _v in zip(["de","fr","es","it","pt-BR","ja","ko","zh-Hans"], _vals): T[_code][_k] = _v

# the 2026-12-03 HIG pass: every remaining user-visible string (tr_a.py and tr_b.py each hold a MORE = {key: [de, fr, es, it, pt-BR, ja, ko, zh-Hans]})
import sys; sys.path.insert(0, os.path.dirname(__file__))
from tr_a import MORE as _A
from tr_b import MORE as _B
for _k, _vals in {**_A, **_B}.items():
    for _code, _v in zip(["de","fr","es","it","pt-BR","ja","ko","zh-Hans"], _vals): T[_code][_k] = _v

# 2026-12-20 pass (UI added since, and the Help window): Tools/tr_new/<code>.json, {English: translation}
import json, glob
for _f in glob.glob(os.path.join(os.path.dirname(__file__), "tr_new", "*.json")):
    _c = os.path.basename(_f)[:-5]
    if _c not in ("missing", "all"): T.setdefault(_c, {})
for _code in list(T):
    _f = os.path.join(os.path.dirname(__file__), "tr_new", _code + ".json")
    if os.path.exists(_f): T[_code].update(json.load(open(_f)))

for code, tab in T.items():
    d = os.path.join(root, code + ".lproj"); os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "Localizable.strings"), "w") as o:
        o.write("/* Machine translation, not reviewed by a native speaker. */\n")
        for k in keys:
            v = tab.get(k)
            if v is None: continue
            o.write('"%s" = "%s";\n' % (k, re.sub(r'(?<!\\)"', '\\"', v)))
print(len(keys), "keys;", ", ".join(sorted(T)))
missing = [k for k in keys if any(k not in t for t in T.values())]
print("keys not in tables:", missing)
# format specifiers must match
for code, tab in T.items():
    for k, v in tab.items():
        a = sorted(re.findall(r"%(?:\d\$)?[@gd]|%%", k)); b = sorted(re.findall(r"%(?:\d\$)?[@gd]|%%", v))
        if a != b and not (k == "%g Minute%@" or k == "%g Second%@"): print("FORMAT MISMATCH", code, k, v)
