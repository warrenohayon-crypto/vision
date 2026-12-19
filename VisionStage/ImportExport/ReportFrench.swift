//
//  ReportFrench.swift
//  VisionStage
//
//  The import and export reports in the UI language (card I-08b; language step P3-01). The
//  interchange packages write their messages in English, which is the app's development
//  language, so `ReportText` shows them unchanged in English and sends them through
//  `ReportFrench` when the app runs in French. The regex table stays in Swift: its capture-group
//  templates don't fit a string catalog.
//
//  French text for the import and export reports. The interchange packages write
//  their report messages and notes in English, and the report has no message codes: only a
//  category per message. So the common messages are recognised by their English wording (one
//  anchored pattern per message template) and rewritten in French; names, files and numbers taken
//  from the source are kept as they are. A message no pattern matches is shown in English, so a
//  wording change in a package degrades to English, never to a wrong translation.
//  AppLogicTests runs the real importers and exporters to check the common messages still match.
//  UI-free.
//

import Foundation
import VisionStageCore

/// A report message or note in the language the app's UI runs in.
nonisolated enum ReportText {
    /// The language the UI resolved to ("en", "fr" …): the first of the app's localizations that
    /// matches the user's preferred languages. Not `Locale.current`, whose region can be French
    /// while the app runs in English (or in a language it doesn't have, which falls back to English).
    static var uiLanguage: String { Bundle.main.preferredLocalizations.first ?? "en" }

    /// `english` (a package's report text) in `language`: unchanged in English and any language
    /// without a report translation, through ``ReportFrench`` in French.
    static func localized(_ english: String, language: String = uiLanguage) -> String {
        switch Locale.Language(identifier: language).languageCode {
        case .french?: ReportFrench.text(english)
        default: english
        }
    }
}

nonisolated enum ReportFrench {
    /// The French text of a report message or note, or the English one if it is not known.
    static func text(_ english: String) -> String {
        let range = NSRange(english.startIndex..., in: english)
        for rule in rules {
            guard let match = rule.regex.firstMatch(in: english, range: range) else { continue }
            return rule.regex.replacementString(for: match, in: english, offset: 0, template: rule.template)
        }
        return english
    }

    /// True if ``text(_:)`` knows this message.
    static func isKnown(_ english: String) -> Bool {
        let range = NSRange(english.startIndex..., in: english)
        return rules.contains { $0.regex.firstMatch(in: english, range: range) != nil }
    }

    private struct Rule {
        let regex: NSRegularExpression
        let template: String
    }

    /// (pattern, template): each pattern matches a whole message; `$1`… in the template are its
    /// groups (a literal `$` is written `\$`). `(.+)` groups hold names, files, numbers or nested English reasons.
    private static let table: [(String, String)] = [
        // Decisions (ResolvedSourceSpace notes; the sheet also shows them as "Lecture").
        (#"Units: (.+) \(from the file\)\."#, "Unités : $1 (lu dans le fichier)."),
        (#"Units: (.+) \(chosen in the import options\)\."#, "Unités : $1 (choisi à l’import)."),
        (#"Units: (.+) \(assumed; the file does not say\)\."#, "Unités : $1 (supposé, le fichier ne le précise pas)."),
        (#"Up axis: (.+) \(from the file\)\."#, "Axe vertical : $1 (lu dans le fichier)."),
        (#"Up axis: (.+) \(chosen in the import options\)\."#, "Axe vertical : $1 (choisi à l’import)."),
        (#"Up axis: (.+) \(assumed; the file does not say\)\."#, "Axe vertical : $1 (supposé, le fichier ne le précise pas)."),
        (#"Extra scale ×(.+) applied\."#, "Échelle supplémentaire ×$1 appliquée."),

        // Every importer (ImportFinisher, MeshSceneBuilder).
        (#"The import is (.+) across, which is very large for a stage\. If it was drawn in millimetres or inches, set the units in the import options\."#,
         "L’import mesure $1 : c’est très grand pour une scène. S’il a été dessiné en millimètres ou en pouces, choisissez les unités dans les options d’import."),
        (#"The import is only (.+) across\. If it was drawn in metres but read as millimetres \(or similar\), set the units in the import options\."#,
         "L’import ne mesure que $1. S’il a été dessiné en mètres mais lu en millimètres (ou l’inverse), choisissez les unités dans les options d’import."),
        (#"Recentred (\d+) mesh\(es\) far from the origin to keep full precision; positions are unchanged\."#,
         "$1 maillage(s) loin de l’origine recentré(s) pour garder toute la précision ; les positions ne changent pas."),
        (#"Import produced an inconsistent document: (.+)"#, "L’import a produit un document incohérent : $1"),
        (#"(\d+) triangles in (\d+) mesh\(es\)\."#, "$1 triangles dans $2 maillage(s)."),
        (#"(\d+) mesh\(es\) in the file are not placed by any node and were skipped\."#,
         "$1 maillage(s) du fichier ne sont placés par aucun objet et ont été ignorés."),

        // MVR import.
        (#"MVR (\S+) from (.+)\."#, "MVR $1 créé par $2."),
        (#"MVR (\S+) \(exporting application not named\)\."#, "MVR $1 (application d’origine non indiquée)."),
        (#"MVR version (.+) is newer than this importer \(1\.x\); unknown parts are kept or reported\."#,
         "La version MVR $1 est plus récente que cet import (1.x) : les parties inconnues sont conservées ou signalées."),
        (#"The file has no <Scene>; nothing to import\."#, "Le fichier n’a pas de <Scene> : rien à importer."),
        (#"(\d+) file\(s\) in the archive are not used by the scene: (.+)\."#, "$1 fichier(s) de l’archive ne sont pas utilisés par la scène : $2."),
        (#"(.+) is not in the archive; its fixtures keep a placeholder type\."#,
         "$1 n’est pas dans l’archive : ses appareils gardent un type provisoire."),
        (#"(.+) could not be read \((.+)\); its fixtures keep a placeholder type\."#,
         "$1 n’a pas pu être lu ($2) : ses appareils gardent un type provisoire."),
        (#"Model “(.+)”: 3DS meshes are not read yet \((.+)\); drawn from its size\."#,
         "Modèle « $1 » : les maillages 3DS ne sont pas encore lus ($2) ; dessiné d’après sa taille."),
        (#"Model “(.+)”: file “(.+)” is not in the archive\."#, "Modèle « $1 » : le fichier « $2 » n’est pas dans l’archive."),
        (#"Model “(.+)”: (.+) could not be read \((.+)\)\."#, "Modèle « $1 » : $2 n’a pas pu être lu ($3)."),
        (#"Model “(.+)” is a built-in (.+) primitive; drawn as a box until primitives are supported\."#,
         "Modèle « $1 » : primitive intégrée « $2 », dessinée comme une boîte pour l’instant."),
        (#"“(.+)” is a (\w+) mesh; \w+ is not read yet \(needs the I-06 decoder\)\."#,
         "« $1 » est un maillage $2, qui n’est pas encore lu."),
        (#"“(.+)” could not be read \((.+)\)\."#, "« $1 » n’a pas pu être lu ($2)."),
        (#"“(.+)”: (\d+) triangles\."#, "« $1 » : $2 triangles."),
        (#"(\d+) object\(s\) have no design layer; they were put on a layer named “Unassigned”\."#,
         "$1 objet(s) sans calque ont été placés sur un calque nommé « Unassigned »."),
        (#"(.+): <(.+)> is kept for export, not used\."#, "$1 : <$2> est conservé pour l’export, sans être utilisé."),
        (#"(.+): unknown element <(.+)> is kept for export\."#, "$1 : l’élément inconnu <$2> est conservé pour l’export."),
        (#"MappingDefinition “(.*)” is kept for export; pixel mapping is not modelled yet\."#,
         "MappingDefinition « $1 » est conservée pour l’export ; le pixel mapping n’est pas encore géré."),
        (#"Application-specific UserData is kept for export, not used\."#,
         "Les données propres à l’application d’origine (UserData) sont conservées pour l’export, sans être utilisées."),
        (#"(.+) has no GDTFSpec; it has no fixture type\."#, "$1 n’a pas de GDTFSpec : il n’a pas de type d’appareil."),
        (#"(.+): mode “(.+)” is not in (.+)\."#, "$1 : le mode « $2 » n’existe pas dans $3."),
        (#"(.+): break (\d+) is patched twice; the first address is kept\."#,
         "$1 : le break $2 est patché deux fois ; la première adresse est gardée."),
        (#"(.+): DMX address “(.+)” \(break (\d+)\) cannot be read\."#, "$1 : l’adresse DMX « $2 » (break $3) est illisible."),
        (#"(.+) has an unreadable matrix; placed at its parent's origin\."#,
         "$1 a une matrice illisible : placé à l’origine de son parent."),
        (#"A fixture aims at (.+), which is not a FocusPoint in this file\."#,
         "Un appareil vise $1, qui n’est pas un point de focus de ce fichier."),
        (#"Mesh “(.+)” is (\d+) m across\. If the exporter wrote glTF in millimetres, set the format setting mvr\.gltfUnit to mm\."#,
         "Le maillage « $1 » mesure $2 m. Si l’application d’origine a écrit le glTF en millimètres, réglez mvr.gltfUnit sur mm."),

        // GDTF and the catalog.
        (#"(.+) has no catalog product; it is drawn from its GDTF\."#,
         "$1 n’a pas d’équivalent dans le catalogue : il est dessiné d’après son GDTF."),
        (#"(.+) → catalog product (.+) \(by partial name\)\."#, "$1 → produit du catalogue $2 (nom partiel)."),
        (#"(.+) → catalog product (.+)\."#, "$1 → produit du catalogue $2."),
        (#"(.+) → (\S+) \(partial name\)\."#, "$1 → produit du catalogue $2 (nom partiel)."),
        (#"(.+) → (\S+)\."#, "$1 → produit du catalogue $2."),
        (#"(.+): (\d+) mode\(s\), (\d+) geometries, (\d+) model\(s\)\."#, "$1 : $2 mode(s), $3 géométries, $4 modèle(s)."),
        (#"(.+): GDTF DataVersion (.+) is newer than this reader knows \(1\.0–2\.0\); unknown parts are ignored\."#,
         "$1 : la version GDTF $2 est plus récente que ce que VisionStage connaît (1.0–2.0) ; les parties inconnues sont ignorées."),
        (#"(.+): GDTF DataVersion is missing or unreadable \((.+)\); read as 1\.x\."#,
         "$1 : version GDTF absente ou illisible ($2) ; lu comme 1.x."),

        // DXF import.
        (#"DXF version (\S+) \((.+)\), binary\."#, "DXF version $1 ($2), binaire."),
        (#"DXF version (\S+) \((.+)\)\."#, "DXF version $1 ($2)."),
        (#"The file is damaged: (.+)\. Everything before that point was imported\."#,
         "Le fichier est endommagé : $1. Tout ce qui précède a été importé."),
        (#"The file has no EOF marker; it may be truncated\."#, "Le fichier n’a pas de marqueur de fin : il est peut-être tronqué."),
        (#"\$INSUNITS = (.+) is not a length unit VisionStage knows; the unit was assumed\."#,
         "\\$INSUNITS = $1 n’est pas une unité connue : l’unité a été supposée."),
        (#"(\d+) block definition\(s\) not used in model space were not imported\."#,
         "$1 définition(s) de bloc non utilisée(s) dans l’espace objet n’ont pas été importées."),
        (#"(\d+) entities have no handle; their IDs come from their order in the file, so editing the drawing may make a re-import duplicate them\."#,
         "$1 entités n’ont pas d’identifiant (handle) : un nouvel import après modification du dessin risque de les dupliquer."),
        (#"(\d+) entities repeat a handle already used; they were given new IDs\."#,
         "$1 entités réutilisent un identifiant (handle) déjà pris : elles ont reçu de nouveaux identifiants."),
        (#"Linetypes, lineweights, text styles and plot settings are not imported\."#,
         "Les types et épaisseurs de ligne, les styles de texte et les réglages d’impression ne sont pas importés."),
        (#"Layer “(.+)” is used but not defined in the layer table; it was created\."#,
         "Le calque « $1 » est utilisé mais pas défini : il a été créé."),
        (#"Points are not imported"#, "Les points ne sont pas importés"),
        (#"Paper-space entities \(sheet layouts\) are not imported"#, "Les entités de l’espace papier (mises en page) ne sont pas importées"),
        (#"Viewports \(sheet layouts\) are not imported"#, "Les fenêtres de présentation ne sont pas importées"),
        (#"(\S+) entities are not supported"#, "Les entités $1 ne sont pas prises en charge"),
        (#"(\S+) is an ACIS solid or surface, which DXF import cannot convert; export it as a mesh \(3DFACE, polyface or MESH\)"#,
         "$1 est un solide ou une surface ACIS, que l’import DXF ne sait pas convertir : exportez-le en maillage (3DFACE, polyface ou MESH)"),
        (#"Polyline width is not imported \(drawn as a centre line\)"#, "La largeur des polylignes n’est pas importée (dessinées en ligne médiane)"),
        (#"Curve- or spline-fit polyline drawn through its fitted vertices"#, "Polyligne lissée dessinée par ses sommets ajustés"),
        (#"Ellipses are drawn as Bézier curves \(within 0\.03 %\)"#, "Les ellipses sont dessinées en courbes de Bézier (à 0,03 % près)"),
        (#"Dimensions are imported as their drawn geometry \(lines, arrows, text\), not as editable dimensions"#,
         "Les cotes sont importées comme leur dessin (lignes, flèches, texte), pas comme des cotes modifiables"),
        (#"Leader drawn as its line; the arrowhead is not imported"#, "Ligne de repère dessinée sans sa flèche"),
        (#"Dimensions are written as lines and text, not as DXF DIMENSION entities"#,
         "Les cotes sont écrites en lignes et texte, pas en entités DIMENSION"),
        (#"Insert of block “(.+)”, which is not defined"#, "Insertion du bloc « $1 », qui n’est pas défini"),
        (#"External reference “(.+)” is not loaded; import the referenced drawing separately"#,
         "La référence externe « $1 » n’est pas chargée : importez le dessin référencé séparément"),
        (#"Block “(.+)” contains itself( \(or nests too deep\))?; this insert was skipped"#,
         "Le bloc « $1 » se contient lui-même (ou est trop imbriqué) : cette insertion a été ignorée"),
        (#"Insert of “(.+)” has a zero scale; 1 was used instead"#, "L’insertion de « $1 » a une échelle nulle : 1 a été utilisé"),
        (#"Hatch pattern “(.*)” imported as its boundary only"#, "Hachure « $1 » importée par son contour seulement"),
        (#"MINSERT of “(.+)” \((\d+)×(\d+)\) imported as a group of instances"#,
         "MINSERT de « $1 » ($2×$3) importé comme un groupe d’instances"),
        (#"Non-planar spline drawn as straight segments"#, "Spline non plane dessinée en segments droits"),
        (#"Rational or high-degree spline drawn as a polyline \((\d+) points per span\)"#,
         "Spline rationnelle ou de degré élevé dessinée en polyligne ($1 points par portion)"),
        (#"(\d+) face\(s\) with invalid vertex indices skipped"#, "$1 face(s) aux sommets invalides ignorée(s)"),

        // 3D files (I-06).
        (#"Written by (.+)\."#, "Créé par $1."),
        (#"Read with Assimp (.+)\."#, "Lu avec Assimp $1."),
        (#"The file requires extensions that may not load correctly: (.+)\."#,
         "Le fichier exige des extensions qui risquent de ne pas se charger correctement : $1."),
        (#"The file has no meshes Assimp could read\."#, "Le fichier ne contient aucun maillage lisible."),
        (#"The USD file does not set metersPerUnit; USD then means centimetres\."#,
         "Le fichier USD ne précise pas metersPerUnit : en USD, cela veut dire centimètres."),
        (#"The USD layer's metadata could not be read; units are unknown\."#,
         "Les métadonnées du fichier USD sont illisibles : les unités sont inconnues."),
        (#"The COLLADA file is X-up, which is not supported; check the orientation\."#,
         "Le fichier COLLADA a l’axe X vers le haut, ce qui n’est pas pris en charge : vérifiez l’orientation."),
        (#"The FBX file uses an unusual right axis; the model may be mirrored or turned\."#,
         "Le fichier FBX utilise un axe droit inhabituel : le modèle peut être inversé ou tourné."),
        (#"Loaded from memory, so the OBJ's \.mtl file was not available\."#,
         "Le fichier .mtl de l’OBJ n’était pas accessible : les matériaux ne sont pas importés."),
        (#"Base-colour texture (.+) is referenced but not imported"#, "La texture de couleur $1 est référencée mais pas importée"),
        (#"Texture (.+) is referenced but not imported"#, "La texture $1 est référencée mais pas importée"),
        (#"Skinned meshes are imported in their bind pose"#, "Les maillages animés (skinning) sont importés dans leur pose de repos"),
        (#"Only the default scene is imported"#, "Seule la scène par défaut est importée"),

        // MVR export (the export report uses the same sheet).
        (#"(.+) embedded unchanged\."#, "$1 inclus sans modification."),
        (#"(.+) is not in the document's files; receiving applications will ask for it or use their own copy\."#,
         "$1 n’est pas dans les fichiers du document : l’application qui recevra le MVR le demandera ou utilisera sa propre copie."),
        (#"(.+): catalog product (.+) has no GDTF; a placeholder GDTF \(size only, one dimmer channel per break\) was written\. Replace it with the manufacturer's file\."#,
         "$1 : le produit du catalogue $2 n’a pas de GDTF ; un GDTF provisoire (taille seule, un canal de gradateur par break) a été écrit. Remplacez-le par le fichier du fabricant."),
        (#"(.+): drawn as a box from its size \(the parametric shape is not part of MVR\)\."#,
         "$1 : dessiné comme une boîte de sa taille (la forme paramétrique n’existe pas en MVR)."),
        (#"(.+): its parameters and catalog product (.+) are kept for VisionStage in the file's UserData; other applications see only its geometry\."#,
         "$1 : ses paramètres et son produit du catalogue $2 sont conservés pour VisionStage dans les UserData du fichier ; les autres applications ne voient que sa géométrie."),
        (#"(.+): its parameters are kept for VisionStage in the file's UserData; other applications see only its geometry\."#,
         "$1 : ses paramètres sont conservés pour VisionStage dans les UserData du fichier ; les autres applications ne voient que sa géométrie."),
        // MVR import of VisionStage's own UserData (PERF-02).
        (#"(.+) was changed in another application; it keeps the file's geometry, without its VisionStage parameters\."#,
         "$1 a été modifié dans une autre application : il garde la géométrie du fichier, sans ses paramètres VisionStage."),
        (#"(\d+) parametric object\(s\) got their VisionStage parameters back from the file\."#,
         "$1 objet(s) paramétrique(s) ont retrouvé leurs paramètres VisionStage depuis le fichier."),
        (#"The file's VisionStage data is version (.+), newer than this version of VisionStage reads; parametric objects keep the file's geometry\."#,
         "Les données VisionStage du fichier sont en version $1, plus récente que ce que cette version de VisionStage sait lire : les objets paramétriques gardent la géométrie du fichier."),
        (#"“(.+)”: MVR has no (.+); it was not exported\."#, "« $1 » : MVR n’a pas d’équivalent ($2) ; non exporté."),
        (#"(.+): MVR has no (.+); written as a group for its children\."#, "$1 : MVR n’a pas d’équivalent ($2) ; écrit comme un groupe pour ses enfants."),
        (#"(\d+) hidden object\(s\) were not exported \(hidden objects, layers or classes\)\."#,
         "$1 objet(s) masqué(s) non exporté(s) (objets, calques ou classes masqués)."),
        (#"Layer “(.+)”: its colour is not part of MVR\."#, "Calque « $1 » : sa couleur n’existe pas en MVR."),
        (#"Class “(.+)”: its colour and material are not part of MVR\."#, "Classe « $1 » : sa couleur et son matériau n’existent pas en MVR."),
        (#"(.+): 2D curves are not part of MVR\."#, "$1 : les courbes 2D n’existent pas en MVR."),
        (#"(.+): record fields are not part of MVR\."#, "$1 : les champs d’enregistrement n’existent pas en MVR."),
        (#"Symbol “(.+)”: 2D curves, lights, cameras and annotations inside it are not part of MVR\."#,
         "Symbole « $1 » : les courbes 2D, lumières, caméras et annotations qu’il contient n’existent pas en MVR."),
        (#"Material “(.+)”: textures are not exported yet\."#, "Matériau « $1 » : les textures ne sont pas encore exportées."),
        (#"(.+) aims at a focus point that is not exported\."#, "$1 vise un point de focus qui n’est pas exporté."),
        (#"(.+) has no fixture type; it is written without a GDTF\."#, "$1 n’a pas de type d’appareil : il est écrit sans GDTF."),
        (#"(.+): generated from the catalog\."#, "$1 : généré d’après le catalogue."),
        (#"MVR is always millimetres, Z up; the requested (.+) was not used\."#,
         "Le MVR est toujours en millimètres, Z vers le haut : le choix $1 n’a pas été utilisé."),

        // CSV reports (P1-01: equipment list and fixture schedule; French since CONTENT-01).
        (#"The list is empty: no equipment in the exported scope\."#, "La liste est vide : aucun matériel dans la sélection exportée."),
        (#"(\d+) item\(s\) have no weight data: weight totals are estimates\."#,
         "$1 élément(s) sans poids connu : les totaux de poids sont des estimations."),
        (#"The schedule is empty: no fixtures in the exported scope\."#, "Le tableau est vide : aucun appareil dans la sélection exportée."),
        (#"(\d+) fixture\(s\) are not patched\."#, "$1 appareil(s) non patché(s)."),

        // PDF sheets (D3-01).
        (#"The document has no sheets: the whole top plan was plotted on one A3 sheet\."#,
         "Le document n’a pas de planche : tout le plan de dessus a été tracé sur une planche A3."),
        (#"(\d+) sheet\(s\) have no viewports\."#, "$1 planche(s) sans fenêtre."),
        (#"The equipment table on (\d+) sheet\(s\) is cut short: (\d+) row\(s\) do not fit\."#,
         "Le tableau du matériel est tronqué sur $1 planche(s) : $2 ligne(s) ne tiennent pas."),
        // Rigging and power estimates (P1-02). The disclaimers come from VisionStageCore.
        (NSRegularExpression.escapedPattern(for: ProductionEstimate.rigging), ProductionEstimate.riggingFrench),
        (NSRegularExpression.escapedPattern(for: ProductionEstimate.power), ProductionEstimate.powerFrench),
        (#"No rigging points \(hoists or support objects\) in the document\."#,
         "Aucun point d’accroche (moteur ou support) dans le document."),
        (#"(\d+) rigging point\(s\) over their working load limit\."#, "$1 point(s) d’accroche au-delà de leur CMU."),
        (#"(\d+) flown item\(s\) have no rigging point or truss above them and are in no load\."#,
         "$1 élément(s) suspendu(s) sans point d’accroche ni structure au-dessus : compté(s) dans aucune charge."),
        (#"Some truss runs have fewer than two rigging points\."#, "Certaines lignes de structure ont moins de deux points d’accroche."),
        (#"(\d+) circuit\(s\) over their breaker rating\."#, "$1 circuit(s) au-delà du calibre de leur disjoncteur."),
        (#"(\d+) device\(s\) are not assigned to a circuit\."#, "$1 appareil(s) sans circuit attribué."),
        // LED pixel map PNG (D1-02).
        (#"“(.+)”: (\d+) × (\d+) pixels, (\d+) × (\d+) cabinets, from y = (\d+)\."#,
         "« $1 » : $2 × $3 pixels, $4 × $5 dalles, à partir de y = $6."),
        (#"There is no parametric LED wall to map in the exported scope\."#,
         "Aucun mur LED paramétrique à cartographier dans la sélection exportée."),
        (#"The pixel map would be (\d+) × (\d+) pixels, larger than this export allows\."#,
         "La carte de pixels ferait $1 × $2 pixels, plus que ce que cet export permet."),
        (#"The pixel map could not be encoded\."#, "La carte de pixels n’a pas pu être encodée."),
    ]

    private static let rules: [Rule] = table.map { pattern, template in
        // Anchored: a rule rewrites a whole message or nothing.
        Rule(regex: try! NSRegularExpression(pattern: "^" + pattern + "$", options: [.dotMatchesLineSeparators]),
             template: template)
    }
}
