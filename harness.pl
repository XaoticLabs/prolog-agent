:- [config].
:- use_module(library(http/http_client)).
:- use_module(library(http/http_json)).
:- use_module(library(readutil)).

zai_url('https://api.z.ai/api/coding/paas/v4/chat/completions').

api_key(Key) :-
    getenv('ZAI_API_KEY', Key).

escape_newlines(In, Out) :-
    split_string(In, "\n", "", Parts),
    atomic_list_concat(Parts, '\\n', Out).

absolute_file_name(Spec, AbsFile) :-
    absolute_file_name(Spec, File, [access(read), file_errors(fail)]),
    !,
    AbsFile = File.
absolute_file_name(Spec, AbsFile) :-
    absolute_file_name(Spec, AbsFile, []).

read_file_tool(Filename, file_result(AbsPath, Content)) :-
    absolute_file_name(Filename, AbsPath, [access(read)]),
    read_file_to_string(AbsPath, Content, []).

list_files_tool(DirName, Files) :-
    working_directory(CWD, CWD),
    (   % try direct absolute
        atomic_list_concat([CWD, DirName], '/', AbsPath),
        exists_directory(AbsPath)
    ->  true
    ;   % try CWD itself if name matches
        file_base_name(CWD, DirName)
    ->  AbsPath = CWD
    ;   % search parent
        file_directory_name(CWD, Parent),
        atomic_list_concat([Parent, DirName], '/', AbsPath),
        exists_directory(AbsPath)
    ),
    directory_files(AbsPath, All),
    exclude([F]>>(F = '.' ; F = '..'), All, Files).

edit_file_tool(Filename, OldContent, NewContent, result(AbsPath, Action)) :-
    working_directory(CWD, CWD),
    directory_file_path(CWD, Filename, AbsPath),
    (   \+ exists_file(AbsPath)
    ->  open(AbsPath, write, Stream),
        write(Stream, NewContent),
        close(Stream),
        Action = created
    ;   read_file_to_string(AbsPath, Content, []),
        (   OldContent = ""
        ->  open(AbsPath, write, Stream),
            write(Stream, NewContent),
            close(Stream)
        ;   sub_string(Content, Before, Length, _, OldContent),
            sub_string(Content, 0, Before, _, Prefix),
            After is Before + Length,
            sub_string(Content, After, _, 0, Suffix),
            atomic_list_concat([Prefix, NewContent, Suffix], Updated),
            open(AbsPath, write, Stream),
            write(Stream, Updated),
            close(Stream)
        ),
        Action = edited
    ).


call_glm(UserMessage, ResponseText) :-
    api_key(Key),
    zai_url(URL),

    RequestBody = json{
        model: "glm-5.1",
        max_tokens: 1024,
        messages: [
            json{role: user, content: UserMessage}
        ]
    },

    format(atom(AuthHeader), 'Bearer ~w', [Key]),

    http_post(
        URL,
        json(RequestBody),
        Response,
        [
            request_header('Authorization'=AuthHeader),
            request_header('Content-Type'='application/json'),
            json_object(term)  % parse as terms, not dicts
        ]
    ),

    % Extract from json([...]) compound terms
    Response = json(Fields),
    member(choices=Choices, Fields),
    Choices = [json(ChoiceFields)|_],
    member(message=json(MsgFields), ChoiceFields),
    member(content=ResponseText, MsgFields).

tool(read_file,
    "Read a file and return its contents. Use when you need to inspect existing code or text.",
    [filename-string]).

tool(list_files,
    "List all files in a directory. Use when you need to explore the project structure or find files.",
    [dirname-string]).

tool(edit_file,
    "Write content to a file. If OldContent is empty, creates or overwrites the file. If OldContent is provided, replaces that exact string with NewContent. Use for creating new files or making targeted edits.",
    [filename-string, old_content-string, new_content-string]).

tool_repr(Name, Desc, Args, Repr) :-
    maplist([Arg-Type, S]>>atomic_list_concat([Arg, ':', Type], S), Args, ArgStrs),
    atomic_list_concat(ArgStrs, ', ', ArgList),
    atomic_list_concat([Name, '(', ArgList, ') - ', Desc], Repr).

tool_list_repr(Repr) :-
    findall(R, (tool(Name, Desc, Args), tool_repr(Name, Desc, Args, R)), Reprs),
    atomic_list_concat(Reprs, '\n', Repr).

system_prompt(Prompt) :-
    tool_list_repr(ToolList),
    atomic_list_concat([
        "You are a coding assistant that helps solve coding tasks.\n",
        "You have access to tools. You MUST use them to complete tasks.\n\n",
        "TOOLS:\n",
        ToolList,
        "\n\nRULES:\n",
        "1. To use a tool you MUST respond with ONLY this exact format and nothing else:\n",
        "tool: TOOL_NAME({\"arg1\": \"value1\"})\n",
        "2. Do NOT explain, do NOT use markdown, do NOT use bash commands.\n",
        "3. You CANNOT do anything without a tool. You have no other capabilities.\n",
        "4. After a tool_result(...) message, continue using tools or answer.\n\n",
        "EXAMPLE:\n",
        "User: create a file called hello.txt with the word hi\n",
        "Assistant: tool: edit_file({\"filename\": \"hello.txt\", \"old_content\": \"\", \"new_content\": \"hi\"})\n"
    ], Prompt).

extract_tool_invocations(Text, Invocations) :-
    split_string(Text, "\n", "\r\t ", Lines),
    include(is_tool_line, Lines, ToolLines),
    maplist(parse_tool_line, ToolLines, Invocations).

is_tool_line(Line) :-
    sub_string(Line, 0, 5, _, "tool:").

parse_tool_line(Line, tool_call(Name, Args)) :-
    sub_string(Line, 5, _, 0, Rest),
    split_string(Rest, "(", " \t", [RawName|JsonParts]),
    split_string(RawName, "", " \t", [Name]),
    atomic_list_concat(JsonParts, "(", WithOpen),
    atom_string(WithOpenAtom, WithOpen),
    string_length(WithOpenAtom, L),
    L1 is L - 1,
    sub_string(WithOpenAtom, 0, L1, _, JsonStr),
    escape_newlines(JsonStr, EscapedJson),
    atom_string(JsonAtom, EscapedJson),
    atom_json_term(JsonAtom, json(Args), []).

execute_llm_call(Conversation, ResponseText) :-
    partition([M]>>(M = message(system, _)), Conversation, SystemMsgs, OtherMsgs),
    (   SystemMsgs = [message(system, SystemContent)|_]
    ->  SystemMsg = json{role: "system", content: SystemContent},
        maplist([message(Role, Content), json{role: RoleStr, content: Content}]>>(
            atom_string(Role, RoleStr)
        ), OtherMsgs, RestMessages),
        Messages = [SystemMsg|RestMessages]
    ;   maplist([message(Role, Content), json{role: RoleStr, content: Content}]>>(
            atom_string(Role, RoleStr)
        ), OtherMsgs, Messages)
    ),
    api_key(Key),
    zai_url(URL),
    RequestBody = json{
        model: "glm-5.1",
        max_tokens: 2000,
        messages: Messages
    },
    format(atom(AuthHeader), 'Bearer ~w', [Key]),
    http_post(
        URL,
        json(RequestBody),
        Response,
        [
            request_header('Authorization'=AuthHeader),
            request_header('Content-Type'='application/json'),
            json_object(term)
        ]
    ),
    Response = json(Fields),
    member(choices=Choices, Fields),
    Choices = [json(ChoiceFields)|_],
    member(message=json(MsgFields), ChoiceFields),
    member(content=ResponseText, MsgFields).

  run_coding_agent_loop :-
    system_prompt(Prompt),
    writeln(Prompt),
    Conversation = [message(system, Prompt)],
    user_loop(Conversation).

user_loop(Conversation) :-
    write('You: '),
    read_line_to_string(user_input, Input),
    (   Input = end_of_file
    ->  true
    ;   append(Conversation, [message(user, Input)], Conv1),
        agent_loop(Conv1, Conv2),
        user_loop(Conv2)
    ).

agent_loop(Conversation, FinalConv) :-
    execute_llm_call(Conversation, Response),
    extract_tool_invocations(Response, Invocations),
    (   Invocations = []
    ->  format("Assistant: ~w~n", [Response]),
        append(Conversation, [message(assistant, Response)], FinalConv)
    ;   handle_tool_calls(Invocations, Conversation, Conv1),
        agent_loop(Conv1, FinalConv)
    ).

handle_tool_calls([], Conversation, Conversation).
handle_tool_calls([tool_call(Name, Args)|Rest], Conversation, FinalConv) :-
    format("Calling tool: ~w ~w~n", [Name, Args]),
    execute_tool(Name, Args, ToolResult),
    term_to_atom(ToolResult, ResultAtom),
    atomic_list_concat(['tool_result(', ResultAtom, ')'], ResultMsg),
    append(Conversation, [message(user, ResultMsg)], Conv1),
    handle_tool_calls(Rest, Conv1, FinalConv).

execute_tool(Name, Args, Result) :-
    (   Name = "read_file"
    ->  member(filename=Filename, Args),
        atom_string(Filename, FilenameStr),
        read_file(FilenameStr, Result)
    ;   Name = "list_files"
    ->  (member(dirname=Path, Args) -> true ; member(path=Path, Args)),
        atom_string(Path, PathStr),
        list_files(PathStr, Result)
    ;   Name = "edit_file"
    ->  member(filename=Filename, Args),
        atom_string(Filename, FilenameStr),
        (member(old_content=OldContent, Args) -> atom_string(OldContent, OldStr) ; OldStr = ""),
        (member(new_content=NewContent, Args) -> atom_string(NewContent, NewStr) ; NewStr = ""),
        edit_file_tool(FilenameStr, OldStr, NewStr, Result)
    ;   Result = error(unknown_tool, Name)
    ).
