import Foundation

/// The words Zoom's and Teams' Mac apps put next to people's names, in every language they come in, so
/// `DesktopCallReader` reads a call the same whatever language it's shown in. Taken from their own
/// translation files on 2026-12-28: Zoom for Mac 7.3.0 (18 languages; its installer's Localizable.strings,
/// `LN_Plist_Accessibility_…`) and Teams' web app (63), which the Mac app shows. Lower case; "#" is a
/// number. The extension has its own copy, `extension/content/call-words.js`.
enum CallWords {
    /// How the lists are written, and what a label's words are turned into before looking them up.
    static func normal(_ text: some StringProtocol) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x200E, 0x200F, 0x202A...0x202C, 0x2066...0x2069: continue // left-to-right marks
            case 0xA0: out.append(" ")
            default:
                if scalar.properties.numericType != .decimal { out.append(scalar) } else if out.last != "#" { out.append("#") }
            }
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines).lowercased().precomposedStringWithCanonicalMapping
    }

    /// A label's parts, "Sharma, Riya, muted" → "Sharma" / "Riya" / "muted", with where each begins.
    /// Arabic and Japanese labels have their own commas.
    static func parts(_ label: String) -> [Substring] {
        label.split(whereSeparator: { ",،、".contains($0) })
    }

    /// `label` up to where `part` begins, without the comma before it.
    static func head(_ label: String, before part: Substring) -> String {
        clean(String(label[..<part.startIndex].dropLast()))
    }

    /// `label` without its last words when they're one of `words` (which may have commas in them).
    /// Teams' Czech has a full stop where a comma belongs, and its Thai only spaces.
    static func cut(_ label: String, _ words: Set<String>) -> String? {
        func before(_ isMark: (Substring) -> Bool) -> String? {
            for index in label.indices.reversed() where isMark(label[index...]) {
                if words.contains(normal(label[index...].dropFirst())) { return clean(String(label[..<index])) }
            }
            return nil
        }
        let thai: ClosedRange<Unicode.Scalar> = "\u{0E00}"..."\u{0E7F}"
        return before { ",،、.".contains($0.first ?? " ") }
            ?? before { $0.first?.isWhitespace == true && $0.dropFirst().unicodeScalars.first.map(thai.contains) == true }
    }

    static func clean(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",،、\u{200e}\u{200f}")))
    }

    /// "Sneha Mishra (Host, me)" → the name, and the lower-case words in the brackets at its end.
    /// Short capitals are neither app's: "Anna (EU)" isn't Portuguese for "Anna (me)".
    static func bracketed(_ text: String) -> (name: String, words: [String])? {
        guard let last = text.last, ")）".contains(last), let open = text.lastIndex(where: { "(（".contains($0) }) else { return nil }
        let name = clean(String(text[..<open]))
        let inside = text[text.index(after: open)...].dropLast()
        if (2...3).contains(inside.count), inside.allSatisfy({ $0.isASCII && $0.isUppercase }) { return nil }
        let words = inside.split(whereSeparator: { ",，、".contains($0) }).map { normal($0) }
        return name.isEmpty || words.isEmpty ? nil : (name, words)
    }

    private static func words(_ list: String) -> Set<String> {
        Set(list.split(separator: "\n").map(String.init))
    }
}

/// Zoom's Mac app.
extension CallWords {
    /// "Sneha Mishra (Host, me)": the user's own row.
    static let zoomMe = words("""
        ben
        eu
        ich
        ikzelf
        io
        ja
        jag
        me
        mezelf
        mich
        mig
        moi
        saya
        tôi
        yo
        я
        我
        自分
        나
        """)
    /// Host, co-host, guest.
    static let zoomRoles = words("""
        anfitrião
        anfitrión
        animateur
        co-host
        co-hôte
        co-organizzatore
        coanfitrião
        coanfitrión
        convidado
        gast
        gość
        guest
        gäst
        gæst
        host
        hôte
        invitado
        invité
        khách
        konuk
        medvärd
        medvært
        moderator
        người chủ trì
        organizzatore
        ortak oturum sahibi
        ospite
        oturum sahibi
        prowadzący
        tamu
        värd
        vært
        współprowadzący
        đồng chủ trì
        гость
        организатор
        соорганизатор
        ホスト
        主持人
        來賓
        共同ホスト
        外部参加者
        联席主持人
        聯席主持人
        访客
        게스트
        공동 호스트
        호스트
        """)
    /// "Riya, Computer audio unmuted, …"
    static let zoomMicOn = words("""
        audio computer attivato
        audio de la computadora no silenciado
        audio komputer dibunyikan
        bei computeraudio stummschaltung deaktiviert
        bilgisayar sesi açıldı
        computer audio unmuted
        computeraudio ingeschakeld
        computerlyden er slået til
        datorljudet aktiverades
        phone audio unmuted
        son de l'ordinateur rétabli
        son du téléphone rétabli
        stummschaltung des telefons deaktiviert
        telefon sesi açıldı
        telefone ativado
        telefonens lyd er slået til
        telefonmikrofon aktiverades
        telefono attivato
        telefoon dempen opgeheven
        telephone unmuted
        telepon dibunyikan
        teléfono no silenciado
        wyciszenie dźwięku z komputera wyłączone
        wyłączone wyciszenie telefonu
        áudio do computador ativado
        âm thanh máy tính được hủy tắt tiếng
        điện thoại được bỏ tắt tiếng
        звук компьютера включен
        звук телефона включен
        ミュート解除されたコンピュータ オーディオ
        电脑音频开启
        电话已解除静音
        電腦音訊開啟
        電話がミュート解除されました
        電話已解除靜音
        전화기 음소거 해제됨
        컴퓨터 오디오 음소거 해제됨
        """)
    /// "…, Computer audio muted", or no audio at all.
    static let zoomMicOff = words("""
        aucun son n'est connecté
        audio computer disattivato
        audio de la computadora silenciado
        audio di telefono disattivato
        audio komputer dibisukan
        bağlı ses yok
        bei computeraudio stummschaltung aktiviert
        bilgisayar sesi kapatıldı
        brak podłączonego dźwięku
        computer audio muted
        computeraudio gedempt
        computerlyd er slået fra
        datorljudet inaktiverades
        dźwięk z komputera wyciszony
        geen audio verbonden
        ingen lyd tilsluttet
        inget ljud anslutet
        kein audio angeschlossen
        không có âm thanh nào được kết nối
        nenhum áudio conectado
        nessun audio collegato
        no audio connected
        no hay audio conectado
        ordinateur mis en sourdine
        phone audio muted
        son du téléphone désactivé
        telefon sessize alındı
        telefon wyciszony
        telefone desativado
        telefonens lyd er slået fra
        telefonmikrofon inaktiverades
        telefonton ausgeschaltet
        telefoon gedempt
        telephone muted
        telepon dibisukan
        teléfono silenciado
        tidak ada audio yang terhubung
        áudio do computador desativado
        âm thanh máy tính bị tắt
        điện thoại bị tắt tiếng
        звук компьютера выключен
        звук телефона выключен
        звуковое устройство не подключено
        ミュートされたコンピュータ オーディオ
        接続されているオーディオはありません
        未连接音频
        未連接音訊
        电脑音频静音
        电话已静音
        電腦音訊靜音
        電話がミュートされました
        電話已靜音
        연결된 오디오 없음
        전화기 음소거됨
        컴퓨터 오디오 음소거됨
        """)
    /// "…, Video on".
    static let zoomVideo = words("""
        aucune vidéo n'est connectée
        bağlı video yok
        brak podłączonego wideo
        bật video
        geen video verbonden
        ingen video ansluten
        ingen video tilsluttet
        kein video angeschlossen
        không có video được kết nối
        nenhum vídeo conectado
        nessun video collegato
        no hay vídeo conectado
        no video connected
        tidak ada video yang terhubung
        tắt video
        video aan
        video aktif
        video an
        video attivo
        video aus
        video av
        video açık
        video disattivo
        video kapalı
        video nonaktif
        video off
        video on
        video på
        video slået fra
        video til
        video uit
        vidéo activée
        vidéo désactivée
        vídeo activado
        vídeo desactivado
        vídeo desligado
        vídeo ligado
        wideo wyłączone
        wideo włączone
        видео вкл.
        видео выкл.
        видео не подключено
        ビデオをオフにする
        ビデオをオンにする
        关闭视频
        开启视频
        接続されているビデオはありません
        未连接视频
        未連接視訊
        開啟視訊
        關閉視訊
        비디오 꺼짐
        비디오 켜짐
        연결된 비디오 없음
        """)
    /// "…, active speaker" (Zoom 7.3.0 has it in English only).
    static let zoomActive = words("""
        actieve spreker
        active speaker
        aktif konuşmacı
        aktiv talare
        aktiv taler
        aktiver sprecher
        aktywny mówca
        diễn giả đang hoạt động
        intervenant actif
        orador activo
        orador ativo
        oratore attivo
        pembicara aktif
        активный докладчик
        アクティブ スピーカー
        当前演讲者
        目前演講者
        현재 발표자
        """)
    /// The participants list's name.
    static let zoomList = words("""
        daftar peserta
        danh sách người tham gia
        deelnemerslijst
        deltagarlista
        elenco dei partecipanti
        katılımcı listesi
        lista de participantes
        lista uczestników
        liste des participants
        liste over deltagere
        participants list
        teilnehmerliste
        список участников
        参会者列表
        参加者リスト
        與會者清單
        참가자 목록
        """)
    /// "Zoom, Sneha Mishra, In a Zoom Meeting, …".
    static let zoomInMeeting = words("""
        em uma reunião zoom
        en réunion zoom
        en una reunión de zoom
        i et zoom-møde
        i ett zoom-möte
        in a zoom meeting
        in een zoom-vergadering
        in einem zoom meeting
        in una riunione zoom
        na spotkaniu zoom
        sedang rapat zoom
        trong cuộc họp zoom
        zoom toplantısında
        zoom ミーティング中
        zoom 회의 참가 중
        в конференции zoom meeting
        在zoom会议中
        在zoom會議中
        """)
    /// "Talking: Riya": what comes before the name.
    static let zoomTalking = words("""
        aan het spreken:
        berbicara:
        conversazione:
        falando:
        hablando:
        konuşan:
        la parole est à :
        mówi:
        sprechen:
        talar:
        taler:
        talking:
        đang nói:
        говорит:
        正在发言：
        正在發言：
        発言中:
        말하는 중:
        """)
}

/// Teams.
extension CallWords {
    /// "Myself video, …": the user's own tile.
    static let teamsMine = words("""
        anteprima condivisione
        aurrebista partekatzen
        bendrinimo peržiūra
        compartir previsualización
        deel tans voorskou
        deilir forskoðun
        dela förhandsgranskning
        deler forhåndsvisning
        deler førehandsvising
        duke bashkëndarë paraafishimin
        fideo o fi fy hun
        forhåndsvisning av deling
        freigabevorschau
        jaetaan esikatselua
        kendi videom
        klip wideo ze mną
        koplietošanas priekšskatījums
        mano vaizdo įrašas
        mans video
        meg sjølv video
        megosztás előnézete
        membagikan pratinjau
        mig själv-video
        minu enda video
        moj video
        myself video
        myself-video
        nire bideoa
        náhled sdílení
        o meu vídeo
        oma video
        o‘zimning videoim
        partage de l’aperçu
        paylaşma önbaxışı
        pratonton perkongsian
        predogled skupne rabe
        pregled deljenja
        pregled dijeljenja
        pretpregled zajedničkog korištenja
        preview ng pagbabahagi
        previzualizare partajare
        previżjoni tal-ixxerjar
        pré-visualização da partilha
        razm solishni ulashish
        rhannu rhagolwg
        s'està compartint la visualització prèvia
        saját videó
        sharing preview
        udostępnianie podglądu
        video af mig selv
        video của chính tôi
        video diri saya
        video e vetes sime
        video for meg selv
        video koji prikazuje mene
        video ng aking sarili
        video o mně
        video over mezelf
        video personale
        video saya sendiri
        video von mir selbst
        videoclip personal
        videom
        videoposnetek »jaz«
        videozapis koji prikazuje mene
        vidjo dwari
        vidéo de moi-même
        vista previa de uso compartido
        visualização do compartilhamento
        vlastné video
        voorbeeld van delen
        vídeo de mi mateix/a
        vídeo de mim mesmo
        vídeo de mí mismo
        zdieľa sa ukážka
        ég-myndefni
        önizleme paylaşma
        ühiskasutuse eelvaade
        đang chia sẻ bản xem trước
        βίντεο για τον εαυτό μου
        προεπισκόπηση κοινής χρήσης
        видео за мене
        визуализация на споделянето
        відео про мене
        менің бейнем
        мое видео
        моји видео записи
        ортақ пайдалануды алдын ала қарау
        попередній перегляд спільного доступу
        преглед дељења
        предварительный просмотр общего доступа
        се споделува прегледот
        собствено видео
        וידאו עצמי
        משתף תצוגה מקדימה
        فيديو خاص بي
        معاينة المشاركة
        ویدیوی خودم
        پیش‌نمایش اشتراک‌گذاری
        खुद का वीडियो
        पूर्वावलोकन साझा करना
        การแสดงตัวอย่างการแชร์
        วิดีโอของตัวเอง
        ຕົວຢ່າງການແຊຣ໌
        ວິດີໂອຂ້ອຍເອງ
        გადახედვის გაზიარება
        ჩემი ვიდეო
        ការចែករំលែកការមើលជាមុន
        វីដេអូរបស់ខ្លួនខ្ញុំ
        共享预览
        共有プレビュー
        共用預覽
        我本人的视频
        我自己的影片
        自分のビデオ
        미리 보기 공유
        본인 비디오
        """)
    /// "…, has context menu": how a tile's label ends.
    static let teamsMenu = words("""
        a un menu contextuel
        a un menu contextuel.
        are meniu contextual
        available ang menu ng konteksto
        bağlam menüsü kullanılabilir
        bağlam menüsü var
        comporte un menu contextuel
        context menu is available
        contextmenu beschikbaar
        có menu ngữ cảnh
        dispose d’un menu contextuel
        dostępne jest menu kontekstowe
        efnisvalmynd er í boði
        er með efnistengda valmynd
        er með efnisvalmynd
        erabilgarri dago laster-menua
        galimas kontekstinis meniu
        ganddo ddewislen cyd-destun
        genvejsmenuen er tilgængelig
        gyda dewislen cyd-destun
        għandu menù kuntestwali
        għandu menù tal-kuntest
        ha il menu contestuale
        har genvejsmenu
        har hurtigmeny
        har kontekst-meny
        har snabbmeny
        has context menu
        hat kontextmenü
        heeft contextmenu
        heeft snelmenu
        helyi menü tartozik hozzá
        helyi menü tartozik hozzá.
        helyi menüvel rendelkezik
        het kontekskieslys
        hi ha un menú contextual disponible
        hiện có menu ngữ cảnh
        hurtigmeny er tilgjengeleg
        hurtigmeny er tilgjengelig
        há menu de contexto
        ima kontekstni izbornik
        ima kontekstni meni
        ima kontekstualni meni
        ima pojavni meni
        ima priročni meni
        ir kontekstizvēlne
        ir īsinājumizvēlne
        k dispozici je kontextová nabídka.
        ka menu kontekstuale
        ka meny konteksti
        ka meny kontekstuale
        kontekskieslys is beskikbaar
        kontekst menuga ega
        kontekst menyu mavjud
        kontekst menyusiga ega
        kontekst menyusiga ega.
        kontekst menyusu var
        kontekst menyusu əlçatandır
        kontekstimenüü on olemas
        kontekstimenüü on saadaval
        kontekstni izbornik je dostupan
        kontekstni meni je dostupan
        kontekstualni meni je dostupan
        kontextmenü ist verfügbar
        kontextmenü vorhanden
        kontextová ponuka je k dispozícii
        laster-menua du
        ma menu kontekstowe
        mae dewislen cyd-destun ar gael
        mae dewislen cyd-destun ganddo
        mae gan [#] ddewislen cyd-destun
        mae ganddi ddewislen cyd-destun
        mae ganddo ddewislen gyd-destun
        may menu ng konteksto
        mayroong menu ng konteksto
        memiliki menu konteks
        mempunyai menu konteks
        meniul contextual este disponibil
        menu de contexto disponível
        menu di scelta rapida disponibile
        menu konteks tersedia
        menyja e kontekstit është në dispozicion
        menù kuntestwali disponibbli
        menú contextual está disponible
        með efnistengda valmynd
        með efnisvalmynd
        með grunnvalmynd
        má kontextovú ponuku
        má místní nabídku
        má místní nabídku.
        o menu de contexto está disponível
        o menú de contexto está dispoñible
        pieejama kontekstizvēlne
        pikavalikko
        pikavalikko on käytettävissä
        priročni meni je na voljo
        présente un menu contextuel
        sadrži kontekstni izbornik
        sadrži kontekstni meni
        sadrži kontekstualni meni
        sisältää pikavalikon
        snabbmeny finns tillgängligt
        tem menu de contexto
        tem um menu de contexto
        ten menú de atallo
        ten menú de contexto
        ten menú emerxente
        tiene menú contextual
        tienes menú contextual
        turi kontekstinį meniu
        té un menú contextual
        un menu contextuel est disponible
        van helyi menü
        verfügt über ein kontextmenü
        weist kontextmenü auf
        έχει μενού περιβάλλοντος
        το μενού περιβάλλοντος είναι διαθέσιμο
        доступне контекстне меню
        доступно контекстное меню
        има контекстно меню
        има контекстуално мени
        има мени со брзи пристапи
        имеет контекстное меню
        контекстно меню е налично
        контекстуални мени је доступан
        контекстуално мени на располагање
        контекстік мәзір қолжетімді
        контекстік мәзірі бар
        має контекстне меню
        садржи контекстуални мени
        содержит контекстное меню
        כולל תפריט הקשרי
        כולל תפריט תלוי הקשר
        תפריט תלוי-הקשר זמין
        دارای منوی بازشو است
        دارای منوی زمینه است
        قائمة السياق متوفرة
        له قائمة سياق
        له قائمة سياقية
        لها قائمة سياق
        منوی زمینه در دسترس است
        يحتوي على قائمة السياق
        يحتوي على قائمة السياق.
        इसका प्रसंग मेनू है
        इसमें कॉन्टेक्स्ट मेनू है
        इसमें प्रसंग मेनू है
        प्रसंग मेनू उपलब्ध है
        प्रसंग मेनू है
        มีเมนูบริบท
        เมนูบริบทพร้อมใช้งาน
        ມີລາຍການຄຳສັ່ງ
        ມີເມນູຍ່ອຍ
        ມີເມນູບໍລິບົດ
        ມີເມນູສະພາບການ
        ເມນູເນື້ອໃນໃຊ້ງານໄດ້
        აქვს კონტექსტური მენიუ
        კონტექსტური მენიუ ხელმისაწვდომია
        មានម៉ឺនុយបរិបទ
        មានម៉ឺនុយបរិបទដែលអាចប្រើបាន
        コンテキスト メニューあり
        コンテキスト メニューを使用できます
        上下文菜单可用
        具有上下文菜单
        具有內容功能表
        具有快顯功能表
        具有操作功能表
        操作功能表可供使用
        상황에 맞는 메뉴 사용 가능
        상황에 맞는 메뉴 있음
        """)
    /// "…, muted, video is on, pinned".
    static let teamsStates = words("""
        # на положба на крената рака
        - видео закреплено
        a interpretar para outras pessoas
        a interpretar por si
        a l'escenari
        a színtéren
        a videókép be van kapcsolva
        a videókép ki van kapcsolva
        aanpassen aan frame
        activouse o son
        adatta a frame
        afdæmpet
        afixado
        afixado, clique para trocar esquemas
        agertokian
        aggiunto
        aggiunto, fare clic per scambiare i layout
        ainguratuta
        ainguratuta, egin klik diseinuak trukatzeko
        aizpildīt rāmi
        ajusta-ho al marc
        ajustar al marco
        ajustar ao quadro
        ajustar à moldura
        ajuster à l'image
        an frame anpassen
        anclado
        anclado, haga clic para intercambiar los diseños
        anclado, haz clic para intercambiar los diseños
        anclados
        ancorat
        ancorat, feu clic per a intercanviar els dissenys
        ancorat, feu clic per intercanviar disposicions
        ancorats
        angeheftet
        angeheftet, zum wechseln der layouts klicken
        angkat tangan
        anpassa till ruta
        ar y llwyfan
        arwyddwr gyda blaenoriaeth
        ativar mudo
        atspējotie
        audio activado
        audio desactivado
        audio disattivato
        audio riattivato
        audioa aktibatu da
        audioa aktibatuta dago
        audioa desaktibatuta
        auf der bühne
        axustar ao marco
        bad network connection indicator
        başqaları üçün tərcümə edilir
        beklemtoon
        beste batzuentzat interpretatzen
        betetze-markoa
        bideoa aktibatuta
        bideoa berriro konektatzen ari da
        bideoa desaktibatuta dago
        bil-ħoss diżattivat
        blogo tinklo ryšio indikatorius
        boshqalar uchun tarjima qilish
        bərkidildi
        bərkidilib
        bərkidilib, düzümləri dəyişdirmək üçün klikləyin
        bật tiếng
        bị tắt tiếng
        chỉ báo kết nối mạng kém
        citu lietotāju interpretēšana
        colori spenti
        componenta video este dezactivată
        con contido destacado
        cu sunet dezactivat
        cyfieithu ar y pryd i chi
        cyfieithu ar y pryd i eraill
        cyfranogwr arwyddwr
        cyfranogwr dehonglydd iaith arwyddion
        cynhyrchydd
        dalībnieks — zīmju valodas lietotājs
        dalībnieks — zīmju valodas tulks
        dangosydd cysylltiad rhwydwaith gwael iawn
        daxil edilib
        deelnemer die gebarentaal gebruikt
        deelnemer die gebarentaal vertolkt
        dehongli ar gyfer pobl eraill
        deltager, som er tegnsprogstolk
        deltakaren er teiknspråkbrukar
        deltakaren er teiknspråktolk
        deltaker – tegnspråkbruker
        deltaker – tegnspråktolk
        dempa
        dempede
        dempet
        demping opphevet
        destacado
        destacado(a)
        di atas pentas
        di tahap rapat
        dibisukan
        dinyahbisukan
        dipinkan
        dipinkan, klik untuk menukar tataletak.
        diqqat markazida
        diqqət mərkəzində saxlanıldı
        diqqət mərkəzində saxlanılıb
        disattivato
        disematkan
        disematkan, klik untuk menukar tata letak
        disorot
        ditumpukan
        diğerleri için tercüme ediliyor
        doitu markoa
        dolmetschen für andere
        dolmetschen für sie
        dopasuj do ramki
        dora u ngrit
        dorë e ngritur
        duke interpretuar për të tjerët
        dvignjena dlan
        dvignjena roka
        døyvd
        døyvde
        e mbërthyer, kliko për të shkëmbyer strukturat
        ei mykistetty
        ekoizlea
        el kaldırdı
        el kaldırma konumu #
        el video está activado
        el video está desactivado
        el vídeo està activat
        el vídeo està desactivat
        el vídeo está activado
        el vídeo está desactivado
        elnémítva
        előnyben részesített jelelő
        em destaque
        emplena el marc
        en escena
        en primer plano
        en primera plana
        en évidence
        encher marco
        erhobene hände
        esiletõstetud
        esiplaanile seatud
        esitusalal
        eskua altxatuta
        eskua altxatuta posizioa #
        eskua jasota
        fastgjort
        fastgjort. klik for at skifte layout
        fastsatt
        felemelt kéz
        felemelt kéz pozíciója #
        fest
        fest, smelltu á til að breyta um uppsetningu
        festa
        festa, klikk for å byte utformingar
        festede
        festet
        festet, klikk for å bytte oppsett
        ffitio i'r ffrâm
        fideo wedi'i ddiffodd
        fideo’n ailgysylltu
        fill frame
        firmatarju prijoritizzat
        fit to frame
        fixada
        fixado
        fixado, clique para alternar os layouts
        fixado, preme para cambiar os deseños
        fixados
        fixat
        fixat, faceți clic pentru a comuta între aspecte
        fixată
        fixouse
        fl-ispotlight
        forgangsraðaður táknmálsnotandi
        fortolker for dig
        frame ausfüllen
        frame vullen
        fremhævet
        fuq il-stadju
        fyld rammen
        fyll ramme
        fyll ruta
        fylla út í ramma
        fäst
        fäst, klicka för att växla layouter
        fästa
        fără sonor
        gebarentaalgebruiker met prioriteit
        gebaretaalgebruikerdeelnemer
        gebaretaalvertolker-deelnemer
        gebärdensprachnutzer
        gedemp
        gedempt
        geprioritiseerde ondertekenaar
        gespotlight
        gestuante priorizado
        gestų kalbos dalyvis
        gestų kalbos vertėjo dalyvis
        giơ tay lên rồi
        görüntü açık
        hand erhoben
        hand erhobene position #
        hand heva
        hand in die opgesteeke posisie #
        hand is opgesteek
        hand omhoog
        hand raised
        hand raised position #
        heva hand
        hevet hånd
        hevet håndposisjon #
        hibás hálózati kapcsolat jelzője
        hljóð af
        hlási sa
        hoshiyani toʻldirish
        huonon verkkoyhteyden ilmaisin
        hånd hevet
        hånd hævet position #
        hånd rakt opp
        hånd, der opløftes
        i fas
        i vendosur
        i çaktivizuar
        id mgħollija
        ietilpināt rāmī
        iffittja fil-frejm
        ignoreret
        il video è disattivato
        il-vidjo attivat
        il-vidjo diżattivat
        il-vidjo qed jikkonnettja mill-ġdid
        il-ħoss attivat
        il-ħoss diżattivat
        il-ħoss ġie attivat
        il-ħoss ġie diżattivat
        im spotlight
        imla l-frame
        imo-ishora tili tarjimoni ishtirokchisi
        imo-ishoradan foydalanadigan ishtirokchi
        imwaħħlin
        in de spotlight gezet
        in die kollig
        in evidenza
        in fase
        inaktiverade
        indicador de conexión de red incorrecta
        indicador de conexión de rede mala
        indicador de conexão de rede ruim
        indicador de connexió de xarxa incorrecte
        indicador de má ligação de rede
        indicateur de mauvaise connexion réseau
        indicator de conexiune slabă la rețea
        indicator voor slechte netwerkverbinding
        indicatore di connessione di rete scarsa
        indikator for dårleg nettverkstilkopling
        indikator for dårlig nettverkstilkobling
        indikator for dårlig netværksforbindelse
        indikator för väldigt dålig nätverksanslutning
        indikator für schlechte netzwerkverbindung
        indikator koneksi jaringan buruk
        indikator loše mrežne veze
        indikatur tat-tqabbid tan-network ħażin
        indikátor nesprávneho sieťového pripojenia
        indikátor špatného síťového připojení
        ini-interpret para sa iba
        ini-interpret para sa iyo
        interpret prioritar al limbajului semnelor
        interpretació per a altres
        interpretación para otros usuarios
        interpretación para usted
        interpretando para outras pessoas
        interpretando para outros
        interpretando para ti
        interpretando para você
        interpretant per a vós
        interpretar para você
        interpretare pentru alte persoane
        interpretazione per altri
        interpretazione per altri utenti
        interpretazione per te
        interpretează pentru dvs.
        interpreteer tans vir ander
        interpreteer tans vir jou
        interpreteren voor anderen
        interpreteren voor jou
        interpretim për ty
        interpreting for others
        interpreting for you
        interpretowanie dla innych osób
        interpretácia pre ostatných
        interprétation pour les autres
        interprétation pour vous
        intérprete priorizado
        ippinjat/a, ikklikkja biex tiskambja l-layout
        ippinjati
        ippinnjat
        isapriyoridad ang signer
        isi bingkai
        isilarazita
        isključen zvuk
        isključene obavijesti
        ispuni okvir
        istaknuto
        izcelts
        izdvojeno
        izklopljen zvok
        izslēgta skaņa
        izslēgts mikrofons
        izveido atkārtotu video savienojumu
        išjungti pranešimai
        išskirta
        išskirtas
        i̇şaret dili kullanıcısı olan katılımcı
        i̇şaret dili çevirmeni katılımcısı
        i̇şarə dili istifadəçisi olan iştirakçı
        i̇şarə dili üzrə şifahi tərcüməçi olan iştirakçı
        jelelő résztvevő
        jelnyelvi tolmács résztvevő
        kalahok ng interpreter ng sign language
        kazalnik slabe omrežne povezave
        kedudukan dinaikkan tangan #
        keret kitöltése
        kerethez igazítás
        khớp với khung
        kiemelt
        kiinnitetty
        kiinnitetty, vaihda asettelut napsauttamalla
        kiinnitetyt
        kinnitatud
        kinnitatud, klõpsake paigutuste vahetamiseks
        kitűzve
        kitűzve, kattintson ide az elrendezések felcseréléséhez
        klusināts
        korisnik znakovnog jezika kojem je dat prioritet
        kuchsiz tarmoq ulanishi indikatori
        kumokonekta muli ang video
        kveikt er á myndsímtali
        kveikt á hljóði
        käsi nostettuna
        käsi nostettuna sijalle #
        käsi on tõstetud
        käsi tõstetud, positsioon #
        käsi ylhäällä
        készítő
        kéz felemelve
        kötü ağ bağlantısı göstergesi
        la vidéo est activée
        la vidéo est désactivée
        la vidéo est désactivée.
        laga að ramma
        lehentasuna duen zeinatzailea
        lisätty valokeilaan
        ljud av
        ljud på
        ljudet har stängts av
        ljudet är avstängt
        ljudet är påslaget
        llaw wedi codi
        llaw wedi codi #
        llaw wedi'i chodi
        llaw wedi’i chodi
        llaw wedi’i chodi #
        llenwi'r ffrâm
        loš indikator mrežne veze
        lyd på
        lyd slået fra
        lyden er slået fra
        lyden er slået til
        løftet hånd
        løftet hånd #
        lấp đầy khung
        mae’r fideo ymlaen
        mahkamlangan
        mahkamlangan, maketlarni almashtirish uchun bosing
        main levée
        man levantada
        mano alzata
        mano levantada
        mbush kornizën
        me zë të bllokuar
        menerjemahkan untuk orang lain
        mengangkat tangan
        menginterpretasikan untuk anda
        menjurubahasakan untuk anda
        menjurubahasakan untuk orang lain
        mentafsir untuk anda
        mentafsir untuk individu lain
        menyambungkan ulang video
        micro activé
        micro désactivé
        microfono disattivato
        mikrofons ieslēgts
        mis(e) en évidence
        mitfi
        muatkan pada bingkai
        mudo
        mudo ativado
        mudo desativado
        muodostetaan uudelleen yhteyttä videoon
        muted
        mykistetty
        mykistetyt
        mykistys poistettu
        myndband endurtengist
        mà alçada
        mână ridicată
        mână ridicată, poziția #
        mão levantada
        mão levantada.
        mão no ar
        mãos erguidas
        na janela de conteúdo
        na janela de conteúdo compartilhado
        na odru
        na području za sastanke
        na pozornici
        na scenie
        na scéne
        na-mute
        na-unmute
        nabarmenduta
        naka-mute
        naka-on ang video
        naka-pin
        naka-pin, i-click para pagpalitin ang mga layout
        naka-spotlight
        nakapatay ang video
        nakataas na kamay
        nakataas na kamay na posisyon #
        nakataas na posisyon ng kamay #
        nasa stage
        nella fase
        người dùng ngôn ngữ ký hiệu được ưu tiên
        người dự là người dùng ngôn ngữ ký hiệu
        người sản xuất
        người tham gia thông dịch ngôn ngữ ký hiệu
        niet gedempt
        no silenciat
        non silenzioso
        nostettu käsi
        notificaciones reactivadas
        notificacions inhabilitades
        notifications désactivées
        notifications réactivées
        notificações desativadas
        notifiche disattivate
        nutildymas atšauktas
        nutildyta
        nutildyti
        näyttämöllä
        némítás feloldva
        në qendër të vëmendjes
        në skenë
        o vídeo está activado
        o vídeo está desactivado
        o vídeo está desativado
        o vídeo está desligado
        o vídeo está passando
        obavijesti su isključene
        on stage
        onemogočeno
        ontdemp
        op verhoog
        opgestoken hand
        opphev demping
        opprekt hand-posisjon #
        osoba koja koristi znakovni jezik
        ovozi yoqildi
        ovozsiz qilindi
        pa zë
        pacelta roka
        pagbibigay-kahulugan para sa iba
        pagkasyahin sa frame
        pakelta ranka
        pakeltos rankos padėtis #
        parlant de llengua de signes amb prioritat
        partecipante all'interprete della lingua dei segni
        partecipante utente della lingua dei segni
        parteċipant firmatarju
        parteċipant tal-interpretu tal-lingwa tas-sinjali
        participant de l'intèrpret de la llengua de signes
        participant de l’interprète de langue des signes
        participant interpret al limbajului semnelor
        participant interpret în limbajul semnelor
        participant parlant de llengua de signes
        participant signant
        participant signeur
        participant(e) signeur
        participante del intérprete de lengua de signos
        participante en intérprete de lingua de signos
        participante intérprete
        participante intérprete de linguagem de sinais
        participante intérprete de língua gestual
        participante señante
        participante signante
        participante signatário
        participante usuario da lingua de signos
        pas in raam
        paskan pada bingkai
        pe zona de conținut partajat
        penandatangan diutamakan
        pengguna bahasa isyarat prioritas
        penunjuk sambungan rangkaian lemah
        pesan dinonaktifkan
        peserta interpreter bahasa isyarat
        peserta penandatangan
        peserta pengguna bahasa isyarat
        peserta pentafsir bahasa isyarat
        piesprausts
        piesprausts, noklikšķiniet, lai pārslēgtu izkārtojumus
        piniwyd
        pinned
        pinned, click to swap layouts
        pis şəbəkə bağlantısı göstəricisi
        pjesëmarrës i interpretuesit të gjuhës së shenjave
        pjesëmarrës që përdor gjuhën e shenjave
        podignut položaj ruke #
        podignuta ruka
        podignute ruke
        podniesiona ręka
        pokazatelj loše mrežne veze
        položaj dvignjene roke #
        položaj podignute ruke #
        položaj podignute ruke#
        ponovno povezivanje videa
        ponovno povezivanje video zapisa
        ponovno vzpostavljanje videopovezave
        ponovo je uključen zvuk
        ponovo uključen zvuk
        ponowne łączenie wideo
        popuni okvir
        posat en primera plana
        posició # de la mà aixecada
        posició # de la mà alçada
        posición # da man levantada
        posición levantada con la mano #
        posisi mengangkat tangan #
        positie opgestoken hand #
        position main levée #
        position à main levée #
        posizione con la mano alzata #
        posizione della mano alzata #
        posição da mão levantada #
        posição de mão levantada #
        posição levantada à mão #
        potrivire la cadru
        pozice zvednuté ruky: #
        pozicioni i dorës së ngritur #
        poziția ridicată cu mâna #
        pozycja # podniesionej ręki
        pozícia požiadania o slovo #
        pożizzjoni bl-idejn mgħollija #
        pożizzjoni mgħollija bl-idejn #
        požiadanie o slovo
        prednostni uporabnik znakovnega jezika
        preencher moldura
        preencher quadro
        premaknjen v ospredje
        prigušeno
        prikvačeno
        prikvačeno, kliknite da biste zamijenili rasporede
        prilagodi okvir
        prilagodi okviru
        priorisierter gebärdensprachnutzer
        priorisoitu viittomakielen käyttäjä
        prioriteetseks määratud viipleja
        prioriterad teckenspråkstolk
        prioriteret tegnsprogstalende
        prioritert tegnspråkbruker
        prioritert teiknspråkbrukar
        prioritet verilən işarə dili istifadəçisi
        prioritetinis gestų kalbos vartotojas
        prioritetni potpisnik
        prioritised signer
        prioritized signer
        prioritizirana osoba koja koristi znakovni jezik
        prioritný používateľ posunkovej reči
        prioritārs zīmju valodas lietotājs
        priorizouse o usuario da lingua de signos
        priorytetowy użytkownik języka migowego
        pripeto
        pripeto, kliknite, če želite zamenjati postavitve
        pripnuté
        pripnuté, kliknutím zameníte rozloženia
        prisegta
        prisegtas, spustelėkite, kad sukeistumėte maketus
        prispôsobiť rámu
        privremeno isključen zvuk
        privremeno isključena obaveštenja
        privremeno isključeno
        privremeno je isključen zvuk
        privremeno je isključeno
        prodiuseris
        producent
        producents
        producer
        productor
        productor/a
        producător
        produsent
        produser
        produtor
        produtsent
        produttore
        produttur
        produzent
        prodyuser
        proizvajalec
        przypięte
        przypięto
        przypięty, kliknij, aby przełączyć układy
        puesto en primer plano
        punan ang frame
        pus în prim plan
        på scene
        på scenen
        përdorues i gjuhës së shenjave me përparësi
        përshtat në kornizë
        připnuto
        připnuté
        připnuté, kliknutím přepnete rozložení
        přizpůsobit rámečku
        qadalgan
        qaldırılmış əl mövqeyi #
        qaldırımış əl
        qed jinterpreta għalik
        qed jinterpreta għall-oħrajn
        qoʻl koʻtarilgan
        qo‘l ko‘tarilgan holatda #
        ramkaga moslash
        reactivado
        reconectando el video
        reconectando vídeo
        reconexión de vídeo
        reconnexion vidéo
        redam
        rellenar marco
        remplir l'image
        riconnessione video
        riempimento frame
        roka pacelta
        roka pacelta pozīcijā #
        ruka je podignuta
        ruka podignuta
        ruka podignuta položaj #
        ruka podignuta u položaju #
        s'està interpretant
        s'està interpretant per a vós
        s'està tornant a connectar el vídeo
        s'ha activat el so
        s'ha aixecat la mà
        s'ha alçat la mà
        s'ha ancorat
        s'ha silenciat
        sabitlendi
        sabitlendi, düzenleri değiştirmek için tıklayın
        sabitlenmiş
        sahnada
        sahnede
        sare-konexio txarraren adierazlea
        satt i rampelyset
        sbotolau
        se reconectează videoclipul
        sem som
        sen son
        ses açıldı
        ses kapatıldı
        sesi kapalı
        sesi kapatıldı
        sessize alınan
        sessize alınmış
        sett i rampelyset
        señante con prioridad
        shënuar në qendër të vëmendjes
        sign language interpreter participant
        signant amb prioritat
        signante con prioridad
        signer na kalahok
        signer participant
        signeur prioritaire
        silenciado
        silenciados
        silenciat
        silenziato
        siz uchun tarjima qilinmoqda
        sizin için yorumluyor
        sizin üçün tərcümə edilir
        skaņa ieslēgta
        slegte-netwerkverbinding-aanwyser
        slikta tīkla savienojuma indikators
        slå på lyd
        slået fra
        slökkt er á mynd
        slökkt á hljóði
        sobita raami
        sobre o escenario
        som ativado
        som desativado
        son activado
        son activé
        son désactivé
        son réactivé
        sovita kehykseen
        spotlighted
        staða uppréttrar handar #
        stlmenie je zrušené
        stlmené
        stlmení
        stlmený
        stummgeschaltet
        stummgeschaltete
        stummschaltung aufgehoben
        suara dimatikan
        suara dinyalakan
        sukut qilingan
        sulle tõlkimine
        summutatud
        sunet activat
        sunet dezactivat
        sur scène
        susitikimo srityje
        səhnədə
        səsi açıldı
        səsi açılıb
        səsiz rejimdən çıxarılıb
        səssiz edildi
        səssiz edilib
        səssiz edilmiş
        səssiz rejimə keçirilib
        tagasaad ng masamang koneksyon sa network
        talpinti į rėmelį
        tangan diacungkan
        tangan diangkat
        teckenspråkstolkande deltagare
        teckenspråkstolkningsdeltagare
        tegnsprogstalende deltager
        teilnehmer des gebärdensprachinterpreters
        teiste jaoks tõlkimine
        thông dịch cho người khác
        tillverkare
        tilpas til rammen
        tilpass til ramme
        tlmočenie pre ostatných
        tlmočenie pre vás
        tlmočí sa pre vás
        tlumočení pro ostatní
        tlumočení pro vás
        tolk tans vir ander
        tolk tans vir jou
        tolka för andra
        tolkar for andre
        tolkar åt dig
        tolke for andre
        tolker for deg
        tolker for dig
        tolking for deg
        tolkning for andre
        tolmačenje za druge
        tolmačenje za vas
        tolmácsolás az ön számára
        tolmácsolás másoknak
        treguesi i lidhjes së keqe të rrjetit
        trên sân khấu
        tulkataan muille
        tulkitseminen puolestasi
        tulko citiem lietotājiem
        tulko jums
        tumačenje za druge
        tumačenje za vas
        tuottaja
        táknmálsnotandi
        täida raam
        täytä kehys
        të vendosura
        tõlgib sulle
        tõlgib teistele
        túlkar fyrir þig
        túlkun fyrir aðra
        túlkun fyrir þig
        tłumaczenie dla ciebie
        tłumaczenie dla innych osób
        təşkilatçı
        u centru pažnje
        u oblast za sastanke
        uczestnik będący tłumaczem języka migowego
        uczestnik będący użytkownikiem języka migowego
        udeleženec je uporabnik znakovnega jezika
        udeleženec tolmača znakovnega jezika
        uitgeschakeld
        uklapa se u okvir
        uključen zvuk
        uklopi u okvir
        umpleți cadrul
        unmuted
        uppmärksammad
        uppräckt hand
        uppräckt handposition #
        upprétt hönd
        uppsträckt hand
        ustuvor imzolovchi
        utente della lingua dei segni con priorità
        utišano
        uz skatuves
        učesnik koji tumači znakovni jezik
        učesnik osoba koja koristi znakovni jezik
        učesnik potpisivanja
        učesnik tumača znakovnog jezika
        uživatel znakového jazyka s prioritou
        užpildo rėmelis
        v oblasti schůzky
        v ospredju
        v popredí
        vaigistamata
        vaigistatud
        vaigistus on välja lülitatud
        vaimennettu
        vaizdas išjungtas
        vaizdo įrašas jungiamas iš naujo
        vaizdo įrašas įjungtas
        varsler er deaktivert
        vasgespeld
        vasgespeld, klik om uitlegte te wissel
        vastgemaakt
        vastgemaakt, klik om indelingen om te wisselen
        vendosur
        vertimas žodžiu jums
        vertimas žodžiu kitiems
        vervaardiger
        video acceso
        video aktif
        video aktivdir
        video bersambung semula
        video deaktiviert
        video dihidupkan
        video dimatikan
        video er på
        video er slået fra
        video er slået til
        video genopretter forbindelse
        video herkoppel tans
        video ir ieslēgts
        video ir izslēgts
        video is aan
        video is af
        video is ingeschakeld
        video is off
        video is on
        video is uitgeschakeld
        video ist ein
        video je isključen
        video je uključen
        video je vklopljen
        video je vypnuté
        video je zapnuté
        video kapalı
        video kobler til på nytt
        video koplar til på nytt
        video nonaktif
        video on sisse lülitatud
        video on välja lülitatud
        video opnieuw verbinding maken
        video qayta ulanmoqda
        video qeyri-aktivdir
        video reconnecting
        video sa znova pripája
        video se ponovo povezuje
        video taasühendamine
        video yeniden bağlanıyor
        video yenidən qoşulur
        video yoqilgan
        video yoqilmagan
        video zapis je isključen
        video đang bật
        video đang tắt
        videoen er av
        videoja duke u rilidhur
        videoja është aktive
        videoja është joaktive
        videokuva ei ole käytössä
        videokuva on käytössä
        videon är avstängd
        videon är på
        videon återansluts
        videoposnetek je izklopljen
        videoverbindung wird wiederhergestellt
        videozapis je isključen
        videozapis je uključen
        videó újracsatlakoztatása
        vigase võrguühenduse näitaja
        viipekeeletõlgist osaleja
        viiplejast osaleja
        viittomakielen tulkki osallistujana
        viittomakielinen osallistuja
        vul raam
        vybraný(á)
        vybráno
        vyplnit rámeček
        vyplniť rám
        vídeo a restabelecer ligação
        vídeo ativado
        vísir um slæma nettengingu
        vị trí giơ tay #
        wedi dad-dewi
        wedi pinio
        wedi pinio, cliciwch i gyfnewid cynlluniau
        wedi tewi
        wedi’i sbotoleuo
        wedi’u tewi
        wideo jest wyłączone
        wideo jest włączone
        wskaźnik złego połączenia sieciowego
        wyciszone
        wyciszono
        wyciszony
        wypełnij ramkę
        wyróżniony
        wyłączono wyciszenie
        yapımcı
        zakačen
        zakačeno
        zakačeno, kliknite da biste zamenili rasporede
        zakačeno, kliknite da biste zamijenili rasporede
        zapolni okvir
        zeinatzailea den parte-hartzailea
        zeinu-hizkuntzarako interpretea den parte-hartzailea
        znovu se připojuje video
        ztlumeno
        ztlumené
        ztlumení zrušeno
        ztlumený
        ztlumený mikrofon
        zuretzat interpretatzen
        zvednutá ruka
        zvok izklopljen
        zvok je izklopljen
        zvok je vklopljen
        zvuk isključen
        zvuk je isključen
        zvuk je ponovo uključen
        zvuk je uključen
        zvuk uključen
        zëri i aktivizuar
        zëri iu çaktivizua
        zëri u aktivizua
        zëri u çaktivizua
        á sviðinu
        án hljóðs
        çerçeveye sığdır
        çerçeveyi doldur
        çərçivəni doldur
        çərçivəyə uyğunlaşdır
        épinglé
        épinglé, cliquez pour permuter les dispositions
        épinglée
        épinglées
        í kastljósi
        í sviðsljósi
        öncelikli işaret dili kullanıcısı
        öne çıkarılan
        öne çıkarıldı
        útsendingarstjóri
        účastník používající znakový jazyk
        účastník používajúci posunkovú reč
        účastník prekladača posunkového jazyka
        účastník tlumočníka znakového jazyka
        übersetzt für andere …
        ülestõstetud käsi
        þátttakandi með táknmálstúlk
        đang kết nối lại video
        đang phiên dịch cho bạn
        đang thông dịch cho bạn
        đang thông dịch cho người khác
        đã bật tiếng
        đã ghim
        đã ghim, bấm để hoán đổi bố trí
        đã giơ tay
        đã tắt thông báo
        đã tắt tiếng
        đã đánh dấu tiêu điểm
        ħoss attivat
        ħoss diżattivat
        əl qaldırıldı
        əl qaldırılıb
        έγινε κατάργηση σίγασης
        ένδειξη κακής σύνδεσης δικτύου
        απενεργοποίηση ειδοποιήσεων
        γέμισμα καρέ
        διακοπή σίγασης
        διερμηνεία για άλλους
        διερμηνεία για εσάς
        δόθηκε προτεραιότητα στον χρήστη νοηματικής γλώσσας
        επανασύνδεση βίντεο
        θέσης υψωμένου χεριού #
        καρφιτσωμένο
        καρφιτσωμένο, κάντε κλικ για εναλλαγή διατάξεων
        καρφιτσωμένος
        καρφιτσώθηκε
        παραγωγός
        προσαρμογή στο καρέ
        σε ανάδειξη
        σε σίγαση
        σηκωμένο χέρι
        σιωπηλό
        στο κεντρικό παράθυρο
        συμμετέχων διερμηνέας νοηματικής γλώσσας
        συμμετέχων χρήστης νοηματικής γλώσσας
        το βίντεο είναι απενεργοποιημένο
        το βίντεο είναι ενεργοποιημένο
        χέρι υψωμένο
        басымдық берілген қол қоюшы
        басқалар үшін аудару
        без звука
        без звуку
        бейне қосулы
        бейне өшірулі
        бейнені қайта қосу
        бекітілген
        бекітілген, макеттерді ауыстыру үшін басыңыз
        бекітілді
        в центре внимания
        вдигната ръка
        вдигната ръка #
        видео включено
        видео закреплено
        видео отключено
        видео је искључен
        видео је укључен
        видеото е вклучено
        видеото е включено
        видеото е изключено
        видеото е исклучено
        видеото се поврзува повторно
        виконує переклад для вас
        вимкнуто
        вклопи во рамка
        вписать в кадр
        відео ввімкнуто
        відео вимкнуто
        дыбыс өшірілген
        дыбысы қосылды
        дыбысы қосылған
        дыбысы өшірілген
        жаман желілік байланыс индикаторы
        жақтауды толтыру
        жақтауға сәйкестендіру
        за розміром рамки
        заглушен
        закачен
        закачени
        закачено
        закачено, кликните да бисте заменили распореде
        закачено, щракнете, за да размените оформленията
        закреплен
        закреплено
        закреплено, щелкните для переключения макетов
        закріплено
        закріплено, клацніть, щоб поміняти макети
        заповнити рамку
        заполнить кадр
        запълване на рамка
        звук вимкнено
        звук вимкнуто
        звук включен
        звук отключен
        звук увімкнуто
        звук је привремено искључен
        звукот е вклучен
        известувањата се исклучени
        издвојено
        изключен звук
        индикатор за лоша мрежна врска
        индикатор за лоша мрежова връзка
        индикатор лоше мрежне везе
        индикатор плохого сетевого подключения
        истакнат
        истакнати
        истакнато
        корисник знаковног језика са приоритетом
        користувач жестової мови з пріоритетами
        крената рака
        көтерілген қол
        маркиран за акцентиране
        маркирано за акцентиране
        микрофон включен
        на сцената
        на сцене
        на сцени
        на сцені
        организатор
        перевод для вас
        перевод для других
        побиране в рамка
        повторне підключення відео
        повторно свързване на видеото
        повторное подключение видео
        подигната рака
        подигнута рука
        поднята рука
        поднята рука в позиции #
        поднятая рука
        позиція піднятої руки #
        положај подигнуте руке #
        положба на крената рака #
        положення піднятої руки #
        поновно повезивање видео записа је у току
        поново укључен звук
        пополни ја рамката
        попуни кадар
        превод за вас
        превод за други
        преустановени
        привремено искључен звук
        приглушено
        пригушено
        придушено
        прикачени
        прикачено
        прикачено, кликнете за да ги замените распоредите
        приоритетное лицо, пользующееся жестовым языком
        приоритизиран корисник на знаковен јазик
        приоритизирано лице, използващо жестомимичен език
        продуцент
        продюсер
        піднята рука
        розпорядник
        с включен звук
        сахнада
        се толкува за вас
        со исклучен звук
        сповіщення вимкнуто
        със звук
        сіз үшін аударылуда
        сіз үшін аударылып жатыр
        толкување за вас
        толкување за други
        толкување за другите
        тумачење за вас
        тумачење за друге
        у фокусі
        у центру пажње
        у центрі уваги
        уведомления отключены
        увімкнено
        уклопи у кадар
        усний переклад для інших
        учасник-користувач жестової мови
        учасник-сурдоперекладач
        участник в преводача в реално време на жестомимичен език
        участник, владеющий жестовым языком
        участник, който е лице, използващо жестомимичен език
        участник-сурдопереводчик
        учесник - потписник
        учесник - толкувач на знаковен јазик
        учесник који користи знаковни језик
        учесник који тумачи знаковни језик
        фокусталған
        ым тілін білетін қатысушы
        ым тілінен аудармашы қатысушы
        індикатор поганого підключення до мережі
        қол көтерілген қалып #
        қолы көтерілген
        באור הזרקורים
        בזירה
        דובר שפת הסימנים משתתף בפגישה
        דובר שפת סימנים מתעדף
        ההשתקה בוטלה
        הווידאו כבוי
        הווידאו מופעל
        הושתק
        התאם למסגרת
        וידאו מתחבר מחדש
        יד מורמת
        יד מורמת במיקום #
        כף יד מורמת
        לא מושתק
        מוצמד
        מוצמד, לחץ כדי להחליף פריסות
        מוצמדים
        מושתק
        מחוון חיבור לא תקין לרשת
        מלא את המסגרת
        מפיק
        מפרש בשבילך
        מתורגמן לשפת הסימנים משתתף בפגישה
        תרגום לאחרים
        احتواء ضمن الإطار
        الترجمة الفورية للآخرين
        الصاق شد، برای جابجایی چیدمان‌ها کلیک کنید
        الصاق‌شده
        الفيديو قيد الإيقاف
        الفيديو قيد التشغيل
        المثبتة
        المنتِج
        امضاکننده اولویت‌دار
        بی‌صدا شد
        بی‌صداشده
        تتم الآن إعادة توصيل الفيديو
        تتم الترجمة الفورية لك
        تتم الترجمة الفورية للآخرين
        تعبئة الإطار
        تم إلغاء كتم الصوت
        تم تسليط الضوء عليه
        تم كتم الصوت
        تم كتم صوته
        تم كتم صوتها
        تمّ تمييزه
        تهیه‌کننده
        در حال اتصال مجدد ویدیو
        در حال ترجمه شفاهی برای دیگران
        در حال ترجمه شفاهی برای شما
        در کانون توجه
        دست‌ بالا رفته
        رفع شخص ما يده
        روی صحنه
        شرکت‌کننده امضا کننده
        شرکت‌کننده مترجم زبان اشاره
        صدا مجدد وصل شد
        صدادار شد
        في اللوحة
        مؤشر اتصال الشبكة سيئ
        متناسب با قاب
        مثبت
        مثبت، انقر لتبديل التخطيطات
        مثبتة
        مستخدم لغة الإشارة ذو الأولوية
        مسلط عليه الضوء
        مشارك مترجم للغة الإشارة
        مشارك مستخدم لغة الإشارة
        مكتوم
        مكتومة الصوت
        موضع يد مرفوعة #
        موقعیت دست بالا #
        نشانگر اتصال شبکه نامناسب
        هادئ
        ویدیو خاموش است
        ویدیو روشن است
        يد مرفوعة
        يد مرفوعة في الموضع #
        پر کردن قاب
        अनम्यूट किया गया
        अन्य लोगों के लिए व्याख्या करना
        आपके लिए व्याख्या करना
        आपके लिए व्याख्या की जा रही है
        उठा हुआ हाथ
        उठे हाथ वाली स्थिति #
        खराब नेटवर्क कनेक्शन संकेतक
        निर्माता
        पिन किया गया
        पिन किया गया, लेआउट स्वैप करने के लिए क्लिक करें
        प्राथमिकता वाला सांकेतिक भाषी
        फ़्रेम में फ़िट करें
        भरण फ़्रेम
        म्यूट किया गया
        वीडियो जारी है
        वीडियो पुनः कनेक्ट हो रहा है
        वीडियो बंद है
        सांकेतिक भाषी वाले प्रतिभागी
        साइन लैंग्वेज इंटरप्रेटर प्रतिभागी
        स्टेज पर
        स्पॉटलाइट किया गया
        हाथ उठाया गया
        กำลังเชื่อมต่อวิดีโอใหม่
        กำลังแปลสำหรับผู้อื่น
        กำลังแปลให้คุณ
        จัดพอดีกับเฟรม
        ตัวบ่งชี้การเชื่อมต่อเครือข่ายไม่ดี
        ปักหมุด
        ปักหมุดแล้ว
        ปักหมุดไว้
        ปักหมุดไว้ ให้คลิกเพื่อสลับเค้าโครง
        ปิดการแจ้งเตือนอยู่
        ปิดการแจ้งเตือนแล้ว
        ปิดเสียงอยู่
        ปิดเสียงแล้ว
        ผู้ผลิต
        ผู้เข้าร่วมตัวแปลภาษามือ
        ผู้เข้าร่วมที่เป็นล่ามภาษามือ
        ยกมือขึ้น
        ยกมือขึ้นที่ตำแหน่ง #
        ยกมือขึ้นที่ตําแหน่ง #
        ล่ามภาษามือลำดับแรก
        วิดีโอปิดอยู่
        วิดีโอเปิดอยู่
        สปอตไลต์
        อยู่บนเวที
        เติมเฟรม
        เปิดเสียงอยู่
        เปิดเสียงแล้ว
        เป็นสปอตไลต์
        ການເຊື່ອມຕໍ່ວິດີໂອຄືນໃໝ່
        ກຳລັງແປພາສາໃຫ້ຄົນອື່ນ
        ກຳລັງແປພາສາໃຫ້ທ່ານ
        ຈັດຕໍາແໜ່ງມືທີ່ຍົກຂຶ້ນ #
        ຍົກມືຂຶ້ນ
        ຍົກມືຂຶ້ນທີ່ຕຳແໜ່ງ #
        ຕື່ມກອບ
        ຕົວ​ຊີ້ບອກການ​ເຊື່ອມ​ຕໍ່​ເຄືອ​ຂ່າຍບໍ່ດີ
        ປັກໝຸດແລ້ວ
        ປັກໝຸດແລ້ວ, ຄລິກເພື່ອສະຫຼັບຮູບແບບ
        ປິດສຽງແລ້ວ
        ຜູ້ທີ່ໃຊ້ພາສາມືທີ່ໄດ້ບູລິມະສິດ
        ຜູ້ຜະລິດ
        ຜູ້ເຂົ້າຮ່ວມຜູ້ລົງນາມ
        ຜູ້​ເຂົ້າ​ຮ່ວມ​ນາຍ​ພາສາ​ມື
        ພໍດ ີກັບ ກອບ
        ຢູ່ເທິງເວທີ
        ວິດີໂອປິດຢູ່
        ວິດີໂອເປີດຢູ່
        ສະປັອດໄລທ໌
        ເປີດສຽງແລ້ວ
        ເຮັດສະປັອດໄລທ໌ແລ້ວ
        გამორჩეულია
        გაშუქებული
        გაშუქებულია
        დადუმებული
        დადუმებულია
        ვიდეო გამორთულია
        ვიდეო ჩართულია
        თარგმნა თქვენთვის
        თარგმნა სხვებისთვის
        ინტერპრეტაცია სხვებისთვის
        მიმდინარეობს ვიდეოს ხელახლა დაკავშირება
        პროდიუსერი
        ჟესტების ენაზე მოსაუბრე მონაწილე
        ჟესტების ენაზე პრიორიტეტული მოსაუბრე
        ჟესტების ენის თარჯიმნის მონაწილე
        სცენაზე
        ქსელის სუსტი კავშირის ინდიკატორი
        ჩამაგრებული
        ჩამაგრებულია, დააწკაპუნეთ განლაგების გასაცვლელად
        ჩარჩოს შევსება
        ჩარჩოში ჩასმა
        ხელი აწეულია
        ხელის აწევის პოზიცია #
        ხმა ჩაირთო
        ხმის გარეშე
        ხმის ჩართვა
        កំពុងបកប្រែសម្រាប់អ្នក
        កំពុងបកប្រែសម្រាប់អ្នកដទៃ
        កំពុងភ្ជាប់វីដេអូឡើងវិញ
        ដាក់ឱ្យសមនឹងស៊ុម
        ទីតាំងលើកដៃឡើង #
        នៅលើឆាក
        បានខ្ទាស់
        បានខ្ទាស់ ចុចដើម្បីប្តូរប្លង់
        បានបិទសំឡេង
        បានបើកសំឡេង
        បានយកចិត្តទុកដាក់
        បានលើកដៃ
        បំពេញស៊ុម
        វីដេអូគឺបើក
        វីដេអូត្រូវបានបិទ
        សូចនាករការបង្ហាញការតភ្ជាប់បណ្តាញអន់
        អ្នកចូលរួមបកប្រែភាសាសញ្ញា
        អ្នកចូលរួមប្រើសញ្ញា
        អ្នកប្រើសញ្ញាដែលមានអាទិភាព
        អ្នកផលិត
        ステージ上
        スポットライトが設定されています
        トリミングする
        ネットワーク接続インジケーターが不良です
        ビデオはオフです
        ビデオを再接続しています
        ピン留め
        ピン留めされました。クリックしてレイアウトを入れ替えます
        ピン留め済み
        フレームに収める
        プロデューサー
        ミュート
        ミュートを除く
        ミュート状態
        ミュート解除
        为其他人翻译
        举手
        举手位置 #
        他のユーザーのために通訳中
        他のユーザー向けに通訳中
        优先显示的手语者
        優先手話利用者
        制作者
        固定
        在演示区域
        在舞台上
        填充帧
        填滿畫面
        已举手
        已取消静音
        已取消靜音
        已固定
        已固定，单击以交换布局
        已禁用通知
        已聚焦
        已舉手
        已設定為靜音
        已設為靜音
        已釘選
        已釘選，按一下以交換版面配置
        已静音
        已靜音
        影片已關閉
        影片重新連線中
        手で挙げた位置 #
        手を挙げました
        手話インタープリターの参加者
        手話利用者の参加者
        手語人員參與者
        手語即時口譯參與者
        手语同传参与者
        手语者参与者
        挙手した位置 #
        挙手しました
        正在为你口译
        正在为其他人口译
        正在為其他人翻譯
        正在為您翻譯
        為其他人口譯
        網路連線品質不良指標
        网络连接错误指示器
        舉手
        舉手的位置#
        製作人
        視訊已開啟
        视频已关闭
        视频已打开
        视频正在重新连接
        調整成畫面
        适应帧大小
        通訳中
        静音
        順序優先的手語人
        고정됨
        고정됨, 레이아웃을 전환하려면 클릭하세요.
        네트워크 연결 불량 표시기
        다른 사용자에게 통역하는 중
        비디오 꺼짐
        비디오 다시 연결 중
        비디오가 켜져 있습니다.
        손 들기
        손 올림
        손을 올린 위치 #
        수화 인터프리터 참가자
        수화 통역사 참가자
        스테이지에서
        스포트라이트됨
        알림 차단됨
        우선 순위가 지정된 수화 통역사
        음소거 해제됨
        음소거됨
        차분한 톤
        통역하는 중
        프레임 채우기
        프레임에 맞춤
        프로듀서
        """)
    /// "Riya (Guest)".
    static let teamsTags = words("""
        allanol
        belum diverifikasi
        bisita
        bên ngoài
        chưa xác minh
        convidado
        convidat
        doğrulanmamış
        dış
        egiaztatu gabe
        ekstern
        eksternal
        eksterni
        estern
        esterno
        extern
        externa
        external
        externe
        externo
        externí
        externý
        externă
        gas
        gast
        gestur
        gjest
        gonbidatua
        gost
        gość
        guest
        gwestai
        gäst
        gæst
        heb ei ddilysu
        hindi na-verify
        host
        hosť
        i ftuar
        i jashtëm
        i paverifikuar
        ikke bekreftet
        ikke bekræftet
        ikkje stadfesta
        inte verifierad
        invitado
        invitat
        invité
        išorinis
        kanpokoa
        khách
        kontrollimata
        konuk
        külaline
        külső
        luar
        luaran
        mehmon
        mhux verifikat
        mistieden
        neapstiprināts
        nem ellenőrzött
        neoverené
        neověřeno
        nepatikrintas
        nepotvrđen
        nepreverjeno
        neprovjereno
        neverificat
        nicht überprüft
        niet-geverifieerd
        niezweryfikowany
        nije provjereno
        no comprobado
        non verificato
        non vérifié
        não verificado
        ongeverifieer
        panlabas
        qonaq
        sen verificar
        sense verificar
        spoljašnje
        svečias
        tamu
        tasdiqlanmagan
        tashqi
        tetamu
        tidak disahkan
        təsdiqlənməyib
        ulkoinen
        unverified
        utanaðkomandi
        użytkownik zewnętrzny
        vahvistamaton
        vanjski
        vanjsko
        vendég
        vieras
        viesis
        väline
        xarici
        ytra
        zewnętrzny
        zunanji
        óstaðfest
        ārējs lietotājs
        εξωτερικός
        επισκέπτης
        μη επαληθευμένες
        внешний
        външен
        външна
        гост
        гостин
        гость
        гість
        зовні
        зовнішній користувач
        надворешен
        не перевірено
        не проверено
        неверификован
        непроверен
        непроверено
        није верификовано
        спољно
        сыртқы
        тексерілмеген
        қонақ
        אורח
        חיצוני
        לא מאומת
        الضيف
        تأییدنشده
        خارجي
        خارجية
        خارجی
        غير مُصدّق
        مهمان
        असत्यापित
        बाहरी
        बाहरी उपयोगकर्ता
        ผู้เยี่ยมชม
        ภายนอก
        ไม่ผ่านการตรวจสอบ
        ບໍ່ໄດ້ຢັ້ງຢືນ
        ພາຍນອກ
        ແຂກ
        გარე
        დაუდასტურებელი
        სტუმარი
        ផ្នែកខាងក្រៅ
        ភ្ញៀវ
        មិនបានផ្ទៀងផ្ទាត់
        ゲスト
        來賓
        外部
        未確認
        未驗證
        未验证
        来宾
        게스트
        외부
        확인되지 않음
        """)
}
