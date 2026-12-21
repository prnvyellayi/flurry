/// Everyday English words, written for Flurry: what a drill line is drawn from before the system word list,
/// whose words are often obscure. Lowercase a to z, 3 to 8 letters. Never the person's own words.
public enum CommonWords {
    public static let all: [String] = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)

    /// The words holding a letter pair.
    public static func holding(_ pair: String) -> [String] { all.filter { $0.contains(pair) } }

    private static let text = """
    the and that have for not with you this but his from they say her she will one all would there their what out
    about who get which when make can like time just him know take people into year your good some could them see
    other than then now look only come its over think also back after use two how our work first well way even new
    want because any these give day most find here thing many those tell very life still should call world need
    feel three state never become between high really another much family leave put old while mean keep student
    why let great same big group begin seem country help talk where turn problem every start hand might show part
    against place such again few case week company system each right program hear question during play run small
    number off always move night live point believe hold today bring happen next without before large million must
    home under water room write mother area national money story young fact month lot study book eye job word
    though business issue side kind four head far black long both little house yes since provide service around
    friend father sit away until power hour game often yet line end among ever stand bad lose however member pay
    law meet car city almost include continue set later name five once white least learn real change team minute
    best several idea kid body nothing ago lead social whether watch together follow parent stop face anything
    create public already speak others read level allow add office spend door health person art sure war history
    party within grow result open morning walk reason low win research girl guy early food moment himself air
    teacher force offer enough across although remember foot second boy maybe toward able age policy love process
    music consider appear actually buy probably human wait serve market die send expect sense build stay fall
    nation plan cut college interest death course someone behind reach local kill six remain effect yeah suggest
    class control raise care perhaps late hard field else pass former sell major require along report role better
    economic effort decide rate strong possible heart drug leader light voice wife whole police mind finally pull
    return free military price less decision explain son hope develop view relation carry town road drive arm true
    federal break thank receive value action full model join season society tax director position player agree
    record pick wear paper special space ground form support event official whose matter everyone center couple
    site project hit base activity star table court produce eat teach oil half easy cost industry figure street
    image itself phone either data cover quite picture clear practice piece land recent describe product doctor
    wall patient worker news test movie certain north personal simply third catch step baby computer type draw
    film tree source red nearly choose cause hair century evidence window listen soon culture billion chance
    brother energy period summer realize hundred plant likely term short letter choice single rule daughter south
    husband floor campaign material economy medical hospital church close thousand risk current fire future wrong
    involve defense anyone increase security bank myself west sport board seek per subject officer private rest
    behavior deal fight throw top quickly past goal bed order author fill focus foreign drop blood upon agency
    push nature color store reduce sound note fine near movement page enter share common poor natural race concern
    series language response dead rise animal factor decade article shoot east save seven artist scene stock
    career despite central eight thus treat beyond happy exactly protect approach lie size dog fund serious occur
    media ready sign thought list simple quality pressure accept answer resource identify left meeting prepare
    disease whatever success argue cup amount ability staff indicate growth loss degree wonder attack herself
    region box training pretty trade election physical lay general feeling standard bill message fail outside
    arrive analysis benefit sex forward lawyer present section glass skill sister crime stage ball enjoy network
    legal final main science green memory card above seat cell nice trial expert spring firm radio visit avoid
    imagine tonight huge finish yourself theory impact respond charge reveal weapon employee peace pain apply
    measure wide shake fly manage chair fish camera politics perform bit weight suddenly discover trip evening
    affect inside unit style adult worry range mention deep edge specific writer trouble fear shoulder middle sea
    dream bar property instead improve stuff claim mouth teeth earth worth truth youth depth wealth method weather
    rather neither gather fourth fifth sixth tenth cloth clothes breath breathe smooth thick thin thirty thirteen
    thread threat throat through thumb thunder path bath math faith birth length strength width ethics theme
    thirst theater therapy thermal thorough quick quiet quote equal quarter queen square request squeeze liquid
    unique journey journal judge juice jump junior jury justice object adjust inject zero zone prize frozen dozen
    lazy crazy amaze breeze freeze puzzle organize text fix mix exit exact example excuse expand express extra
    extreme index relax complex context knife knock knee known knot kitchen kick king key keyboard bike lake cook
    block clock check neck luck duck truck track van vast vote river wave active native wake warm wash waste weak
    wet wheel wild wind wine wing winter wire wise wish woman wood wool worse award flower tower lower yellow
    borrow narrow typing typed yard symbol copy busy sorry hurry bright sight tight sigh laugh cough rough tough
    bought brought caught taught height neighbor string strike stream stress stretch strict struggle straight
    strange stranger strategy plane planet plastic plate please plenty plus apple sample purple bridge brief broad
    broken brown brush branch brand brave bread print pride prime prince profit promise proper proud prove train
    travel trend trick trust try flag flat flight float flow fluid glad global glove glow glue clean clever click
    client climb cloud club drink dry dress grab grade grain grand grant grass gray greet grid guard guess guest
    guide scale scan school score screen script scroll search secret select skin skip sky slow smart smell smile
    smoke snow soft solid solve song sort soup speed spell spin split spot spread shape sharp sheet shelf shell
    shift shine ship shirt shoe shop shot shout shut chain chapter chart cheap cheese chest chicken chief child
    photo phrase graph angle angry ankle apart arise army arrange array arrow aside asleep atom attach attend
    august aunt autumn average awake aware basic basket battle beach bean bear beat beauty became began behave
    being belong below belt bench bend beside bird bite blame blank blend blind blow blue boat bone bonus boot
    border born boss bottle bottom bowl brain cabin cable cake calm camp canal candy capital captain carbon
    careful cargo carpet cash castle casual cattle ceiling cement circle citizen classic clay coach coast coat
    code coffee coin cold collect column combine comfort command comment compare compete complete concert confirm
    connect contain content contest convert corner correct cotton count county courage cousin crack craft crash
    cream credit crew crop cross crowd crown cruel cry curve custom cycle daily damage dance danger dark date dawn
    deaf dear debate debt deck deer delay deliver demand deny depend desert design desk detail device diet dinner
    dirt dirty dish distant divide double doubt draft drama duty eager eagle ear earn ease eastern echo edit
    editor egg elbow elder elect electric element eleven email empty enable enemy engine entire entry error escape
    essay estate exam exist fabric fairly fame familiar famous fancy farm farmer fashion fast fat fault favor
    feature fee feed fellow female fence festival fever fiber fiction fifty file filter finger flame flash flavor
    flesh fold folk forest forget fork formal format fortune forty frame fresh front fruit fuel fun funny gain gap
    garage garden gas gate gear gentle gift giant given goat gold golf gone govern grace habit hall handle hang
    harbor hardly harm hat hate heat heavy hello hero hide hill hint hire hobby hole holiday honest honey honor
    horse host hotel humor hungry hunt ice ideal ignore ill impose inch income indeed inform inner input insect
    insist intend invite iron island item jacket jeans jewel joke keen kept label labor lack ladder lady lamp lane
    laptop last latter launch layer leaf league lean leather lemon lend lesson liberty library license lift limit
    link lion lip load loan lock log lonely loose lord loud lovely lucky lunch machine magic mail maintain manner
    map march margin mark marry mass master match mate meal meat medal medium melt menu mercy mere metal meter
    mild milk mill minor mirror miss mobile mode modern modest moon moral motion motor mount mouse mud muscle
    museum mystery nail nasty navy nearby neat needle nerve nest net noble nobody nod noise none noon normal nose
    novel nurse nut obey ocean odd offend olive onion online onto opera option orange orbit ordinary organ origin
    ought ounce outer oven owe own owner pace pack paint pair pale palm pan panel pants park partly partner
    passage patch pause peak pen pencil penny pepper permit pet piano pile pilot pin pine pink pipe pitch pity
    pizza plain pocket poem poet polite pond pool pop port pose post pot potato pound pour powder prayer prefer
    pretend prevent priest prison proof pump punch pupil pure purpose rabbit rail rain random rank rapid rare raw
    reader rear recall recipe refer reflect refuse regard regret reject relate relief rely remind remote remove
    rent repair repeat reply rescue resist resort retain retire reward rhythm rice rich ride ring roast rock roll
    roof root rope rose round route row royal rub rude ruin rural rush sad safe sail salad salary salt sand sauce
    scared senior sentence settle seventy shade shadow shallow shame sheep shock shore shower sick silent silk
    silly silver similar sink slave sleep slice slide slight slip slope snake soap soccer sock soil soldier
    somehow soul sour spare spider spirit spoon stable stair stamp steady steal steam steel stem stick stiff
    stomach stone storm stove strip stupid sugar suit sun super supply surely surface survey sweet swim swing
    switch sword tail tale tall tank tape target task taste tea tear teen temple tend tent tie tiny tip tire tired
    title toe tomato tone tongue tool tooth topic total touch tour towel toy trace traffic trap tray tribe tube
    tune tunnel twelve twenty twice twin twist ugly uncle union unite unless unlike upper upset urban urge useful
    usual valley vary vehicle version vessel victim video village violent virtue vision volume wage wagon waist
    wander warn wedding weekend welcome whale wheat whisper whistle widely willing wipe witness wolf wooden wound
    wrap yell
    """
}
